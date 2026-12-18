import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/localization/supported_languages.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/cache/artwork_cache_manager.dart';
import '../../../core/cache/metadata_cache_store.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../core/platform/url_opener.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/tv_directional_focus.dart';
import '../../../core/widgets/tv_text_field_focus.dart';
import '../../../shared/models/anilist_models.dart';
import '../../addons/application/addon_sources_provider.dart';
import '../../addons/application/sora_addons_provider.dart';
import '../../addons/presentation/sora_web_setup.dart';
import '../../calendar/application/calendar_items_provider.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../downloads/application/download_settings.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../downloads/domain/download_inventory.dart';
import '../../library/application/canonical_library_repository.dart';
import '../../library/application/google_drive_sync_controller.dart';
import '../../library/application/local_library_provider.dart';
import '../../library/data/google_drive_account_client.dart';
import '../../library/presentation/google_drive_login_flow.dart';
import '../../library/presentation/library_import_flow.dart';
import '../../metadata/application/metadata_cache_provider.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/data/russian_catalog_cache.dart';
import '../../metadata/data/tmdb_metadata_provider.dart';
import '../../mirushin_id/presentation/mirushin_id_section.dart';
import '../../player/application/player_settings.dart';
import '../../player/data/discord_rpc_service.dart';
import '../../player/domain/player_models.dart';
import '../../player/presentation/widgets/player_diagnostics_controls.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/domain/tracker_models.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../tracking/presentation/anilist_login_flow.dart';
import '../../tracking/presentation/tracker_login_flow.dart';
import '../../watch_party/application/watch_party_connection_settings.dart';
import '../../watch_party/data/relay_protocol.dart';
import '../../watch_party/domain/watch_party_models.dart';
import '../../watch_party/presentation/self_hosted_relay_info_button.dart';
import '../application/desktop_update_controller.dart';
import '../application/mirushin_backup_service.dart';
import '../application/settings_state.dart';
import '../application/update_checker_provider.dart';
import '../data/workspace_preferences_store.dart';
import 'content_safety_section.dart';
import 'mirushin_backup_file.dart';
import 'platform_age_section.dart';
import 'third_party_licenses.dart';
import 'widgets/google_drive_library_sync_row.dart';
import 'widgets/library_export_section.dart';
import 'widgets/library_sync_source_row.dart';
import 'widgets/settings_widgets.dart';
import 'widgets/support_mirushin_card.dart';

enum _SettingsGroup {
  preferences('Preferences', Icons.tune_rounded),
  connections('Connections', Icons.link_rounded),
  playback('Playback', Icons.play_circle_outline_rounded),
  data('Data and storage', Icons.storage_rounded),
  app('App information', Icons.info_outline_rounded);

  const _SettingsGroup(this.label, this.icon);
  final String label;
  final IconData icon;
}

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key, this.openConnections = false});
  final bool openConnections;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  _SettingsGroup _selected = _SettingsGroup.preferences;
  final Set<_SettingsGroup> _visited = {_SettingsGroup.preferences};

  @override
  void initState() {
    super.initState();
    if (widget.openConnections) {
      _selected = _SettingsGroup.connections;
      _visited.add(_selected);
    }
  }

  void _showGroup(_SettingsGroup group) {
    setState(() {
      _selected = group;
      _visited.add(group);
    });
  }

  @override
  Widget build(BuildContext context) {
    final SettingsState settings = ref.watch(settingsProvider);
    final SettingsController controller = ref.read(settingsProvider.notifier);
    final CatalogMode catalogMode = ref.watch(catalogModeProvider);
    final bool aniList = catalogMode == CatalogMode.anilist;
    final Map<_SettingsGroup, List<Widget>> groups =
        <_SettingsGroup, List<Widget>>{
          _SettingsGroup.preferences: <Widget>[
            _AppearanceSection(settings: settings, controller: controller),
            _LanguageSection(
              settings: settings,
              controller: controller,
              showMetadataLanguage: !aniList,
            ),
            const ContentSafetySection(),
            if (aniList && settings.hasAniListSession)
              const _AniListSettingsShortcutSection(),
          ],
          _SettingsGroup.connections: <Widget>[
            const MirushinIdSection(),
            if (DistributionProfile.current.hasNativeAgeProvider)
              const PlatformAgeSection(),
            if (aniList) const _AccountSection(),
            if (aniList) const _TrackerConnectionsSection(),
            const _GoogleDriveSyncSection(),
            _ApiConnectionsSection(settings: settings, controller: controller),
            if (DiscordRpcService.isSupported)
              _DiscordRpcSection(settings: settings, controller: controller),
          ],
          _SettingsGroup.playback: const <Widget>[
            _PlayerEngineSection(),
            if (offlineDownloadsAvailable) _DownloadsSection(),
            _WatchPartySection(),
          ],
          _SettingsGroup.data: <Widget>[
            const _LibrarySyncSection(),
            const LibraryExportSection(),
            const _BackupSection(),
            const _LibraryDiagnosticsSection(),
            _CacheSection(settings: settings, controller: controller),
          ],
          _SettingsGroup.app: <Widget>[
            const _UpdateSection(),
            const _AboutSection(),
            if (const {
              DistributionProfile.desktop,
              DistributionProfile.androidIndependent,
              DistributionProfile.iosIndependent,
              DistributionProfile.officialWeb,
            }.contains(DistributionProfile.current))
              const SupportMiruShinCard(),
          ],
        };
    final theme = Theme.of(context);
    final Widget panes = IndexedStack(
      index: _selected.index,
      sizing: StackFit.expand,
      children: <Widget>[
        for (final group in _SettingsGroup.values)
          if (_visited.contains(group))
            ExcludeFocus(
              excluding: group != _selected,
              child: ListView(
                key: PageStorageKey<String>('settings-${group.name}'),
                primary: false,
                padding: EdgeInsets.only(
                  bottom: group == _SettingsGroup.preferences
                      ? AppSpacing.lg
                      : AppSpacing.xxl,
                ),
                children: [
                  for (final (index, section) in groups[group]!.indexed) ...[
                    if (index > 0) const SizedBox(height: 20),
                    section,
                  ],
                ],
              ),
            )
          else
            const SizedBox.shrink(),
      ],
    );
    final Widget content = LayoutBuilder(
      builder: (context, constraints) {
        final bool wide = constraints.maxWidth >= 790;
        final Widget menu = PopupMenuButton<_SettingsGroup>(
          tooltip: context.t('Settings'),
          initialValue: _selected,
          onSelected: _showGroup,
          itemBuilder: (_) => [
            for (final group in _SettingsGroup.values)
              CheckedPopupMenuItem(
                value: group,
                checked: group == _selected,
                child: Text(context.t(group.label)),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    context.t(_selected.label),
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                const Icon(Icons.expand_more_rounded, size: 18),
              ],
            ),
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide)
              PageHeading(context.t('Settings'))
            else
              OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                children: [PageHeading(context.t('Settings')), menu],
              ),
            const SizedBox(height: 12),
            Expanded(
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 174,
                          child: ListView(
                            primary: false,
                            padding: const EdgeInsets.only(top: 12),
                            children: [
                              for (final group in _SettingsGroup.values)
                                Semantics(
                                  selected: _selected == group,
                                  child: Material(
                                    color: Colors.transparent,
                                    child: ListTile(
                                      dense: !TvPlatform.isAndroidTv,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      selectedTileColor:
                                          theme.colorScheme.primaryContainer,
                                      contentPadding:
                                          const EdgeInsetsDirectional.only(
                                            start: 10,
                                            end: 6,
                                          ),
                                      leading: Icon(group.icon, size: 17),
                                      minLeadingWidth: 17,
                                      horizontalTitleGap: 10,
                                      title: Text(context.t(group.label)),
                                      selected: _selected == group,
                                      selectedColor:
                                          theme.colorScheme.onPrimaryContainer,
                                      onTap: () => _showGroup(group),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),

                        const SizedBox(width: 28),
                        Expanded(child: panes),
                      ],
                    )
                  : panes,
            ),
          ],
        );
      },
    );
    return AdaptivePage(
      maxWidth: 1080,
      child: TvPlatform.isAndroidTv
          ? TvDirectionalFocus(child: content)
          : content,
    );
  }
}

class _UpdateSection extends ConsumerWidget {
  const _UpdateSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<UpdateInfo?> update = ref.watch(updateCheckerProvider);
    final DesktopUpdateState installState = ref.watch(
      desktopUpdateControllerProvider,
    );
    return update.when(
      data: (UpdateInfo? info) {
        if (info == null || !info.hasUpdate) return const SizedBox.shrink();
        final bool automaticUpdate = ref
            .read(desktopUpdateControllerProvider.notifier)
            .canInstall(info);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SettingsSection(
              title: context.t('Update available'),
              icon: Icons.system_update_alt_rounded,
              children: <Widget>[
                SettingsRow(
                  title: context.t('New version available'),
                  subtitle: _settingsUpdateSubtitle(
                    context,
                    info,
                    installState,
                  ),
                  trailing: FilledButton.icon(
                    onPressed: installState.isBusy
                        ? null
                        : () => unawaited(_installDesktopUpdate(ref, info)),
                    icon: installState.isBusy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_rounded),
                    label: Text(
                      _settingsUpdateButtonLabel(
                        context,
                        installState,
                        automaticUpdate: automaticUpdate,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
          ],
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, _) => const SizedBox.shrink(),
    );
  }
}

Future<void> _installDesktopUpdate(WidgetRef ref, UpdateInfo info) async {
  final bool handled = await ref
      .read(desktopUpdateControllerProvider.notifier)
      .installAndRestart(info);
  if (!handled) await openExternalUrl(info.releaseUrl);
}

String _settingsUpdateSubtitle(
  BuildContext context,
  UpdateInfo info,
  DesktopUpdateState state,
) {
  final String? status = switch (state.phase) {
    DesktopUpdatePhase.idle => null,
    DesktopUpdatePhase.downloading =>
      state.progress == null
          ? context.t('Downloading update')
          : '${context.t('Downloading update')} ${(state.progress! * 100).round()}%',
    DesktopUpdatePhase.preparing => context.t('Preparing update'),
    DesktopUpdatePhase.restarting => context.t('Restarting to finish update'),
    DesktopUpdatePhase.failed =>
      '${context.t('Automatic update failed')}: ${state.error ?? context.t('Unknown error')}',
  };
  return status == null ? info.tagName : '${info.tagName} · $status';
}

String _settingsUpdateButtonLabel(
  BuildContext context,
  DesktopUpdateState state, {
  required bool automaticUpdate,
}) {
  return switch (state.phase) {
    DesktopUpdatePhase.downloading =>
      state.progress == null
          ? context.t('Downloading update')
          : '${(state.progress! * 100).round()}%',
    DesktopUpdatePhase.preparing => context.t('Preparing update'),
    DesktopUpdatePhase.restarting => context.t('Restarting'),
    DesktopUpdatePhase.failed => context.t('Retry'),
    DesktopUpdatePhase.idle => context.t(
      automaticUpdate ? 'Update' : 'Download',
    ),
  };
}

class _WatchPartySection extends ConsumerStatefulWidget {
  const _WatchPartySection();

  @override
  ConsumerState<_WatchPartySection> createState() => _WatchPartySectionState();
}

class _WatchPartySectionState extends ConsumerState<_WatchPartySection> {
  final TextEditingController _relayController = TextEditingController();
  final _pairing = TextEditingController();
  WatchPartyConnectionMode _mode = WatchPartyConnectionMode.defaultConnection;
  WatchPartyConnectionSettings? _shown;
  bool _testing = false;
  String? _result;
  bool _resultIsError = false;

  @override
  void dispose() {
    _pairing.dispose();
    _relayController.dispose();
    super.dispose();
  }

  Future<void> _verifyRelay({required bool save}) async {
    setState(() {
      _testing = true;
      _result = null;
    });
    try {
      final store = ref.read(watchPartyConnectionSettingsProvider.notifier);
      final uri = WatchPartyRelayUrl.parse(_relayController.text);
      final key = _pairing.text.trim();
      if (save) {
        await store.saveRelay(uri.toString(), key);
      } else {
        await ref
            .read(partyRelayApiProvider)
            .testConnection(
              uri.toString(),
              key.isEmpty ? await store.keyFor(uri) : key,
            );
      }
      if (!mounted) return;
      if (save) _pairing.clear();
      setState(() {
        _result = context.t(
          save ? 'Relay settings saved.' : 'Worker verified.',
        );
        _resultIsError = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _result = context.t(switch (error) {
          FormatException e => e.message,
          WatchPartyRelayException e => e.message,
          _ => 'Could not save the Worker connection.',
        });
        _resultIsError = true;
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _reset() async {
    await ref
        .read(watchPartyConnectionSettingsProvider.notifier)
        .resetToDefault();
    if (!mounted) return;
    setState(() {
      _mode = WatchPartyConnectionMode.defaultConnection;
      _relayController.clear();
      _pairing.clear();
      _result = context.t('Default connection restored.');
      _resultIsError = false;
    });
  }

  Future<void> _useDefault() async {
    _pairing.clear();
    await ref.read(watchPartyConnectionSettingsProvider.notifier).useDefault();
    if (!mounted) return;
    setState(() {
      _mode = WatchPartyConnectionMode.defaultConnection;
      _result = context.t('Default connection selected.');
      _resultIsError = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<WatchPartyConnectionSettings> settings = ref.watch(
      watchPartyConnectionSettingsProvider,
    );
    final WatchPartyConnectionSettings? loaded = settings.value;
    if (loaded != null && _shown != loaded) {
      _shown = loaded;
      _pairing.clear();
      _mode = loaded.mode;
      _relayController.text = loaded.relayUrl ?? '';
    }
    final ColorScheme colors = Theme.of(context).colorScheme;
    return SettingsSection(
      title: context.t('Watch with Friends'),
      icon: Icons.groups_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('Watch party'),
          subtitle: context.t(
            'Create or join a room to watch the same episode in sync. Each device '
            'plays its own local stream; only playback control is shared.',
          ),
          trailing: FilledButton.icon(
            onPressed: () => context.push(AppRoutes.watchParty),
            icon: const Icon(Icons.groups_rounded),
            label: Text(context.t('Open')),
          ),
        ),
        const Divider(),
        SettingsRow(
          title: context.t('Connection Mode'),
          subtitle: context.t(
            'Default stays peer-to-peer. Select a relay only when the default connection does not work on your network.',
          ),
          trailing: DropdownButtonFormField<WatchPartyConnectionMode>(
            key: ValueKey<WatchPartyConnectionMode>(_mode),
            initialValue: _mode,
            items: <DropdownMenuItem<WatchPartyConnectionMode>>[
              DropdownMenuItem<WatchPartyConnectionMode>(
                value: WatchPartyConnectionMode.defaultConnection,
                child: Text(context.t('Default')),
              ),
              DropdownMenuItem<WatchPartyConnectionMode>(
                value: WatchPartyConnectionMode.selfHostedRelay,
                child: Text(context.t('Self-hosted Relay')),
              ),
            ],
            onChanged: settings.isLoading || _testing
                ? null
                : (WatchPartyConnectionMode? value) {
                    if (value == null) return;
                    setState(() => _mode = value);
                    if (value == WatchPartyConnectionMode.defaultConnection) {
                      _useDefault();
                    }
                  },
          ),
        ),
        if (_mode == WatchPartyConnectionMode.selfHostedRelay)
          SettingsRow(
            title: context.t('Worker address'),
            subtitle: context.t(
              'Pair your own Worker to create rooms. Guests only need the invite link.',
            ),
            fullWidthTrailing: true,
            trailing: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                TextField(
                  controller: _relayController,
                  enabled: !_testing,
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    hintText: 'https://example.workers.dev',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: _pairing,
                  enabled: !_testing,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: context.t('Pairing key'),
                    hintText: loaded?.paired == true ? '••••••••' : null,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.sm,
                        children: <Widget>[
                          FilledButton.icon(
                            onPressed: _testing
                                ? null
                                : () => _verifyRelay(save: true),
                            icon: const Icon(Icons.save_rounded),
                            label: Text(context.t('Save')),
                          ),
                          OutlinedButton.icon(
                            onPressed: _testing
                                ? null
                                : () => _verifyRelay(save: false),
                            icon: _testing
                                ? const SizedBox.square(
                                    dimension: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.wifi_rounded),
                            label: Text(context.t('Test Connection')),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            onPressed: _testing ? null : _reset,
                            child: Text(context.t('Reset to Default')),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    const SelfHostedRelayInfoButton(),
                  ],
                ),
                if (_result != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    _result!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: _resultIsError ? colors.error : colors.primary,
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _AniListSettingsShortcutSection extends StatelessWidget {
  const _AniListSettingsShortcutSection();

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: context.t('AniList Settings'),
      icon: Icons.tune_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('AniList Settings'),
          subtitle: context.t(
            'Open AniList profile content settings, list preferences, and MiruShin sync options.',
          ),
          trailing: FilledButton.icon(
            onPressed: () => context.go(AppRoutes.profileSettings),
            icon: const Icon(Icons.arrow_forward_rounded),
            label: Text(context.t('Open')),
          ),
        ),
      ],
    );
  }
}

class _LibrarySyncSection extends ConsumerWidget {
  const _LibrarySyncSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasPendingImports =
        ref.watch(pendingProviderAccountPreviewsProvider).value?.isNotEmpty ==
        true;
    return SettingsSection(
      title: context.t('Library sync'),
      icon: Icons.sync,
      children: <Widget>[
        const LibrarySyncSourceRow(),
        SettingsRow(
          title: context.t('Import list from file'),
          subtitle: context.t('MyAnimeList XML or Shikimori JSON'),
          trailing: OutlinedButton.icon(
            onPressed: () => showLibraryImportDialog(context),
            icon: const Icon(Icons.file_upload_outlined),
            label: Text(context.t('Import')),
          ),
        ),
        if (hasPendingImports)
          SettingsRow(
            title: context.t('New tracker account needs review'),
            trailing: FilledButton(
              onPressed: () => context.go(AppRoutes.libraryImport),
              child: Text(context.t('Import library')),
            ),
          ),
      ],
    );
  }
}

class _LibraryDiagnosticsSection extends StatelessWidget {
  const _LibraryDiagnosticsSection();

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: context.t('Diagnostics'),
      icon: Icons.history_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('Library Log'),
          subtitle: context.t(
            'See library changes, fix sync issues, and undo changes.',
          ),
          trailing: FilledButton.icon(
            onPressed: () => context.go(AppRoutes.librarySync),
            icon: const Icon(Icons.history_rounded),
            label: Text(context.t('Open')),
          ),
        ),
      ],
    );
  }
}

class _GoogleDriveSyncSection extends ConsumerStatefulWidget {
  const _GoogleDriveSyncSection();

  @override
  ConsumerState<_GoogleDriveSyncSection> createState() =>
      _GoogleDriveSyncSectionState();
}

class _GoogleDriveSyncSectionState
    extends ConsumerState<_GoogleDriveSyncSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final AsyncValue<GoogleDriveSyncState> asyncState = ref.watch(
      googleDriveSyncControllerProvider,
    );
    final GoogleDriveSyncState? state = asyncState.value;
    final int pendingDriveChanges =
        ref.watch(pendingDriveDeliveryCountProvider).value ?? 0;
    final bool connected = state?.connected == true;
    final bool configured = state?.configured == true;
    final bool syncing = state?.syncing == true;
    final bool libraryEnabled = ref.watch(
      settingsProvider.select(
        (settings) => settings.googleDriveLibrarySyncEnabled,
      ),
    );
    String status = !configured
        ? context.t(
            'Google OAuth is not configured in this build. Local Library and tracker sync continue normally.',
          )
        : connected
        ? state?.lastSyncAt == null
              ? context.t('Connected. Waiting for the first sync.')
              : '${context.t('Last sync')}: ${_formatDriveTime(state!.lastSyncAt!)}'
        : context.t(
            'Back up preferences and progress in your Google Drive. Library sync is optional.',
          );
    if (connected && pendingDriveChanges > 0) {
      status =
          '$status • ${context.t('Waiting to sync')}: '
          '$pendingDriveChanges';
    }
    if (connected && state?.deferredForPlayback == true) {
      status = context.t('Sync resumes after playback.');
    }
    if (connected && state?.checking == true) {
      status = '$status • ${context.t('Checking for updates…')}';
    }

    return SettingsSection(
      title: context.t('Google Drive Sync'),
      icon: connected ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded,
      children: <Widget>[
        if (connected)
          GoogleDriveAccountCard(
            account: state?.account,
            status: status,
            syncing: syncing,
            syncStage: state?.syncStage,
            progress: state?.progress,
            transferredBytes: state?.transferredBytes ?? 0,
            totalBytes: state?.totalBytes ?? 0,
            processedItems: state?.processedItems ?? 0,
            totalItems: state?.totalItems ?? 0,
            driveUsageBytes: state?.driveUsageBytes,
            cloudEntryCount: libraryEnabled ? state?.cloudEntryCount : null,
            busy: _busy,
            onSync: _syncNow,
            onCancel:
                syncing &&
                    ref
                        .read(googleDriveSyncControllerProvider.notifier)
                        .canCancelSync
                ? ref
                      .read(googleDriveSyncControllerProvider.notifier)
                      .cancelSync
                : null,
            onDisconnect: _disconnect,
            onDeleteCloudData: _deleteCloudAccount,
          )
        else
          SettingsRow(
            title: 'Google Drive',
            subtitle: status,
            fullWidthTrailing: true,
            trailing: FilledButton.icon(
              onPressed: !configured || _busy ? null : _connect,
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.login_rounded),
              label: Text(context.t('Connect Google Drive')),
            ),
          ),
        SettingsRow(
          title: context.t('Sync across devices'),
          subtitle: context.t(
            'Drive syncs portable settings, progress and eligible addon links. Sign in separately on each device. Older backups may contain credentials.',
          ),
        ),
        const GoogleDriveLibrarySyncRow(),
        if (state?.lastError != null)
          Text(
            _googleDriveErrorText(context, state!.lastError!),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }

  Future<void> _connect() async {
    setState(() => _busy = true);
    try {
      await loginGoogleDrive(context, ref);
    } on Object catch (error) {
      debugPrint('Google Drive sign-in failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.t('Could not connect to Google Drive. Please try again.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncNow() async {
    setState(() => _busy = true);
    try {
      await ref.read(googleDriveSyncControllerProvider.notifier).syncNow();
    } on Object catch (error) {
      debugPrint('Google Drive manual sync failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.t('Google Drive sync failed. Please try again.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    try {
      await ref.read(googleDriveSyncControllerProvider.notifier).disconnect();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteCloudAccount() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(context.t('Delete account?')),
        content: Text(
          context.t(
            'This deletes all MiruShin data from Google Drive and disconnects this device. Your Google account is not deleted, and your local library stays on this device.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.t('Delete account')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(googleDriveSyncControllerProvider.notifier)
          .deleteCloudDataAndDisconnect();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.t('Drive account and synced data were deleted.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class GoogleDriveAccountCard extends StatelessWidget {
  const GoogleDriveAccountCard({
    super.key,
    required this.account,
    required this.status,
    required this.syncing,
    required this.syncStage,
    required this.progress,
    required this.transferredBytes,
    required this.totalBytes,
    required this.processedItems,
    required this.totalItems,
    required this.driveUsageBytes,
    required this.cloudEntryCount,
    required this.busy,
    required this.onSync,
    required this.onCancel,
    required this.onDisconnect,
    required this.onDeleteCloudData,
  });

  final GoogleDriveAccountProfile? account;
  final String status;
  final bool syncing;
  final String? syncStage;
  final double? progress;
  final int transferredBytes;
  final int totalBytes;
  final int processedItems;
  final int totalItems;
  final int? driveUsageBytes;
  final int? cloudEntryCount;
  final bool busy;
  final VoidCallback onSync;
  final VoidCallback? onCancel;
  final VoidCallback onDisconnect;
  final VoidCallback onDeleteCloudData;

  @override
  Widget build(BuildContext context) {
    final String? avatarUrl = account?.avatarUrl;
    final Widget identity = Row(
      children: <Widget>[
        CircleAvatar(
          radius: 24,
          backgroundColor: Theme.of(
            context,
          ).colorScheme.surfaceContainerHighest,
          backgroundImage: avatarUrl == null
              ? null
              : CachedNetworkImageProvider(avatarUrl),
          child: avatarUrl == null
              ? Icon(
                  Icons.person_rounded,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                )
              : null,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                account?.title ?? 'Google Drive',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (account?.email.isNotEmpty == true)
                Text(
                  account!.email,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                status,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.success),
              ),
              if (driveUsageBytes != null) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  cloudEntryCount == null
                      ? context.tf(
                          'MiruShin data in Drive: {size}',
                          <String, Object?>{
                            'size': _formatStorageSize(driveUsageBytes!),
                          },
                        )
                      : context.tf(
                          'MiruShin data in Drive: {size} · {count} library entries',
                          <String, Object?>{
                            'size': _formatStorageSize(driveUsageBytes!),
                            'count': cloudEntryCount ?? 0,
                          },
                        ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ],
    );
    final Widget actions = Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        FilledButton.icon(
          onPressed: busy || syncing ? null : onSync,
          icon: syncing
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.sync_rounded),
          label: Text(context.t('Sync now')),
        ),
        if (syncing && onCancel != null)
          OutlinedButton.icon(
            onPressed: onCancel,
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(context.t('Cancel sync')),
          ),
        OutlinedButton.icon(
          onPressed: busy || syncing ? null : onDisconnect,
          icon: const Icon(Icons.logout_rounded),
          label: Text(context.t('Disconnect')),
        ),
        FilledButton.icon(
          onPressed: busy || syncing ? null : onDeleteCloudData,
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          icon: const Icon(Icons.delete_forever_rounded),
          label: Text(context.t('Delete account')),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (constraints.maxWidth < 720) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    identity,
                    const SizedBox(height: AppSpacing.md),
                    actions,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Flexible(flex: 2, fit: FlexFit.tight, child: identity),
                  const SizedBox(width: AppSpacing.lg),
                  Flexible(flex: 3, child: actions),
                ],
              );
            },
          ),
          if (syncing) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            LinearProgressIndicator(value: progress),
            const SizedBox(height: AppSpacing.xs),
            Text(
              _driveProgressLabel(context),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }

  String _driveProgressLabel(BuildContext context) {
    final String stage = context.t(syncStage ?? 'Syncing…');
    if (totalBytes > 0) {
      return '$stage ${_formatStorageSize(transferredBytes)} / '
          '${_formatStorageSize(totalBytes)}';
    }
    if (totalItems > 0) return '$stage $processedItems / $totalItems';
    return stage;
  }
}

String _formatStorageSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const List<String> units = <String>['KB', 'MB', 'GB', 'TB'];
  double value = bytes / 1024;
  int index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index += 1;
  }
  final int decimals = value >= 100
      ? 0
      : value >= 10
      ? 1
      : 2;
  return '${value.toStringAsFixed(decimals)} ${units[index]}';
}

String _googleDriveErrorText(BuildContext context, String error) {
  const String prefix = 'drive.partialSync:';
  if (!error.startsWith(prefix)) return context.t(error);
  const Map<String, String> labels = <String, String>{
    'account': 'Accounts',
    'preferences': 'Settings',
    'addons': 'Addons',
    'playback': 'Watch progress',
  };
  final String items = error
      .substring(prefix.length)
      .split(',')
      .map((String value) => labels[value])
      .whereType<String>()
      .map(context.t)
      .toSet()
      .join(', ');
  return context.tf(
    'Some data could not be synced: {items}. MiruShin will retry.',
    <String, Object?>{'items': items},
  );
}

String _formatDriveTime(DateTime value) {
  final DateTime local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

class _DiscordRpcSection extends StatelessWidget {
  const _DiscordRpcSection({required this.settings, required this.controller});

  final SettingsState settings;
  final SettingsController controller;

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: 'Discord RPC',
      icon: Icons.integration_instructions_rounded,
      children: <Widget>[
        SettingsRow(
          title: 'Enable Discord Rich Presence',
          subtitle:
              'Show what you are watching in Discord on desktop. Player Settings can still disable it per player.',
          trailing: CompactSwitch(
            value: settings.discordRpcEnabled,
            onChanged: controller.setDiscordRpcEnabled,
          ),
        ),
      ],
    );
  }
}

class _ApiConnectionsSection extends ConsumerWidget {
  const _ApiConnectionsSection({
    required this.settings,
    required this.controller,
  });

  final SettingsState settings;
  final SettingsController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode catalogMode = ref.watch(catalogModeProvider);
    final bool showTmdb = catalogMode == CatalogMode.tmdb;
    final bool showAniList = catalogMode == CatalogMode.anilist;
    return SettingsSection(
      title: context.t('API Connections'),
      icon: Icons.cloud_sync_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('Fanart.tv API key'),
          subtitle: context.t(
            'An optional personal key gives you earlier access to new Gallery backgrounds.',
          ),
          trailing: _TextSettingField(
            initialValue: settings.fanartTvApiKey,
            hintText: context.t('Enter Fanart.tv API key'),
            obscureText: true,
            onChanged: controller.setFanartTvApiKey,
          ),
        ),
        const SizedBox(height: AppSpacing.xxl),
        if (showTmdb) ...<Widget>[
          SettingsRow(
            title: context.t('Use custom API key'),
            subtitle: context.t(
              'Use your own TMDB Read Access Token. Some builds require one to browse TMDB.',
            ),
            trailing: CompactSwitch(
              value: settings.tmdbUseCustomKey,
              onChanged: controller.setTmdbUseCustomKey,
            ),
          ),
          if (settings.tmdbUseCustomKey)
            SettingsRow(
              title: context.t('TMDB Read Access Token'),
              subtitle: context.t(
                'Stored in secure platform storage. Do not commit secrets.',
              ),
              trailing: _TextSettingField(
                initialValue: settings.tmdbReadAccessToken,
                hintText: context.t('Enter TMDB API Read Access Token'),
                obscureText: true,
                onChanged: controller.setTmdbReadAccessToken,
              ),
            ),
          SettingsRow(
            title: context.t('TMDB language'),
            subtitle: context.t(
              'Controlled by Metadata language. App language only changes interface text.',
            ),
            trailing: _TextSettingField(
              initialValue: settings.effectiveTmdbLanguage,
              hintText: 'en-US',
              onChanged: controller.setTmdbLanguage,
            ),
          ),
          SettingsRow(
            title: context.t('TMDB region'),
            trailing: _TextSettingField(
              initialValue: settings.tmdbRegion,
              hintText: 'US',
              onChanged: controller.setTmdbRegion,
            ),
          ),
          SettingsRow(
            title: context.t('TMDB connection'),
            subtitle: settings.hasTmdbToken
                ? context.t('Configured')
                : context.t('Not configured'),
            trailing: OutlinedButton.icon(
              onPressed: settings.hasTmdbToken
                  ? () => _testTmdbConnection(context)
                  : null,
              icon: const Icon(Icons.verified_rounded),
              label: Text(context.t('Test connection')),
            ),
          ),
        ],
        if (kIsWeb) ...<Widget>[
          if (showTmdb) const SizedBox(height: AppSpacing.xxl),
          SettingsRow(
            title: 'Sora Web',
            subtitle: context.t(
              'Connect a personal Cloudflare Worker for Sora addons.',
            ),
            trailing: OutlinedButton.icon(
              icon: const Icon(Icons.cloud_outlined),
              onPressed: () => showSoraWebSetup(context),
              label: const Text('Sora Web'),
            ),
          ),
        ],
        if (showAniList) ...<Widget>[
          if (kIsWeb) const SizedBox(height: AppSpacing.xxl),
          SettingsRow(
            title: context.t('AniList mobile client ID'),
            subtitle:
                '${context.t('AniList mobile redirect')}: ${AppConstants.aniListMobileRedirectUri}',
            trailing: _TextSettingField(
              initialValue: settings.anilistMobileClientId,
              hintText: AppConstants.aniListMobileClientId,
              onChanged: controller.setAniListMobileClientId,
            ),
          ),
          SettingsRow(
            title: context.t('AniList desktop client ID'),
            subtitle:
                '${context.t('AniList desktop redirect')}: ${AppConstants.aniListDesktopRedirectUri}',
            trailing: _TextSettingField(
              initialValue: settings.anilistDesktopClientId,
              hintText: AppConstants.aniListDesktopClientId,
              onChanged: controller.setAniListDesktopClientId,
            ),
          ),
          SettingsRow(
            title: context.t('AniList desktop callback port'),
            subtitle: 'http://localhost:${settings.anilistDesktopPort}/',
            trailing: _TextSettingField(
              initialValue: settings.anilistDesktopPort.toString(),
              hintText: AppConstants.aniListDesktopCallbackPort.toString(),
              keyboardType: TextInputType.number,
              onChanged: (String value) {
                final int? port = int.tryParse(value);
                if (port != null && port > 0) {
                  controller.setAniListDesktopPort(port);
                }
              },
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _testTmdbConnection(BuildContext context) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    String message;
    try {
      final verified = await TmdbMetadataProvider(
        readAccessToken: settings.effectiveTmdbReadAccessToken,
        language: settings.effectiveTmdbLanguage,
        region: settings.tmdbRegion,
      ).verifyCredentials();
      message = verified
          ? 'TMDB credentials verified.'
          : 'TMDB could not verify the token.';
    } on DioException catch (error) {
      message = error.response?.statusCode == 401
          ? 'TMDB rejected the token. Check the API Read Access Token in your TMDB account settings.'
          : 'Could not connect to TMDB. Try again later.';
    } on Exception {
      message = 'Could not connect to TMDB. Try again later.';
    }
    if (!context.mounted) return;
    messenger.showSnackBar(SnackBar(content: Text(context.t(message))));
  }
}

class _TextSettingField extends StatelessWidget {
  const _TextSettingField({
    required this.initialValue,
    required this.hintText,
    required this.onChanged,
    this.obscureText = false,
    this.keyboardType,
  });

  final String initialValue;
  final String hintText;
  final ValueChanged<String> onChanged;
  final bool obscureText;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 340),
      child: TvTextFieldFocus(
        child: TextFormField(
          key: ValueKey<String>('$hintText:$initialValue'),
          initialValue: initialValue,
          obscureText: obscureText,
          keyboardType: keyboardType,
          decoration: InputDecoration(hintText: hintText),
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class _TrackerConnectionsSection extends ConsumerWidget {
  const _TrackerConnectionsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SettingsState settings = ref.watch(settingsProvider);
    final SettingsController controller = ref.read(settingsProvider.notifier);

    return SettingsSection(
      title: context.t('Connections'),
      icon: Icons.link_rounded,
      children: <Widget>[
        SettingsRow(
          title: settings.hasAniListSession
              ? context.tf('Connections for {name}', <String, Object?>{
                  'name': settings.anilistViewerName ?? 'AniList',
                })
              : context.t('No active AniList account'),
          subtitle: context.t(
            'MAL and Shikimori connections belong to this AniList account and switch with it.',
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        SettingsRow(
          title: 'MyAnimeList',
          subtitle: settings.hasMalSession
              ? (settings.malViewerName ?? context.t('Connected'))
              : context.t('Not connected'),
          trailing: _TrackerConnectButton(
            connected: settings.hasMalSession,
            onConnect: () => loginMal(context, ref),
            onDisconnect: () async {
              await controller.disconnectMal();
              ref.invalidate(trackerAnimeListProvider);
            },
          ),
        ),
        if (!kIsWeb) ...<Widget>[
          SettingsRow(
            title: context.t('Use custom MyAnimeList credentials'),
            trailing: CompactSwitch(
              value: settings.malUseCustomCredentials,
              onChanged: controller.setMalUseCustomCredentials,
            ),
          ),
          if (settings.malUseCustomCredentials) ...<Widget>[
            SettingsRow(
              title: context.t('MyAnimeList Client ID (Desktop)'),
              subtitle: context.t(
                'From the MAL app whose redirect is the localhost callback.',
              ),
              trailing: _TextSettingField(
                initialValue: settings.malCustomClientIdDesktop,
                hintText: '0a1b2c3d...',
                onChanged: controller.setMalCustomClientIdDesktop,
              ),
            ),
            SettingsRow(
              title: context.t('MyAnimeList Client ID (Mobile)'),
              subtitle: context.t(
                'From the MAL app whose redirect is app://mirushin/auth.',
              ),
              trailing: _TextSettingField(
                initialValue: settings.malCustomClientIdMobile,
                hintText: '0a1b2c3d...',
                onChanged: controller.setMalCustomClientIdMobile,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
        ],
        // Shikimori
        SettingsRow(
          title: 'Shikimori',
          subtitle: settings.hasShikimoriSession
              ? (settings.shikimoriViewerName ?? context.t('Connected'))
              : context.t('Not connected'),
          trailing: _TrackerConnectButton(
            connected: settings.hasShikimoriSession,
            onConnect: () => loginShikimori(context, ref),
            onDisconnect: () async {
              await controller.disconnectShikimori();
              ref.invalidate(trackerAnimeListProvider);
            },
          ),
        ),
        if (!kIsWeb) ...<Widget>[
          SettingsRow(
            title: context.t('Use custom Shikimori credentials'),
            trailing: CompactSwitch(
              value: settings.shikimoriUseCustomCredentials,
              onChanged: controller.setShikimoriUseCustomCredentials,
            ),
          ),
          if (settings.shikimoriUseCustomCredentials) ...<Widget>[
            SettingsRow(
              title: context.t('Shikimori Client ID'),
              trailing: _TextSettingField(
                initialValue: settings.shikimoriCustomClientId,
                hintText: '0a1b2c3d...',
                onChanged: controller.setShikimoriCustomClientId,
              ),
            ),
            SettingsRow(
              title: context.t('Shikimori Client Secret'),
              subtitle: context.t(
                'Stored in secure platform storage. Do not commit secrets.',
              ),
              trailing: _TextSettingField(
                initialValue: settings.shikimoriCustomClientSecret,
                hintText: '••••••••',
                obscureText: true,
                onChanged: controller.setShikimoriCustomClientSecret,
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _TrackerConnectButton extends StatelessWidget {
  const _TrackerConnectButton({
    required this.connected,
    required this.onConnect,
    required this.onDisconnect,
  });

  final bool connected;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    if (connected) {
      return OutlinedButton.icon(
        onPressed: onDisconnect,
        icon: const Icon(Icons.logout_rounded, size: 18),
        label: Text(context.t('Disconnect')),
      );
    }
    return FilledButton.icon(
      onPressed: onConnect,
      icon: const Icon(Icons.login_rounded, size: 18),
      label: Text(context.t('Connect')),
    );
  }
}

class _AccountSection extends ConsumerWidget {
  const _AccountSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SettingsState settings = ref.watch(settingsProvider);
    final SettingsController controller = ref.read(settingsProvider.notifier);

    final bool connected = settings.hasAniListSession;
    final bool needsReconnect =
        connected &&
        ref
                .watch(trackerProviderHealthProvider)
                .value?[TrackerSource.anilist]
                ?.availability ==
            TrackerProviderAvailability.authRequired;
    final String name = settings.anilistViewerName ?? 'AniList';
    final String? avatarUrl = settings.anilistAvatarUrl;
    final List<AniListSavedAccount> saved = settings.anilistSavedAccounts;

    return SettingsSection(
      title: context.t('AniList Accounts'),
      icon: Icons.manage_accounts_rounded,
      children: <Widget>[
        // Active account
        _AccountCard(
          name: name,
          avatarUrl: avatarUrl,
          isActive: true,
          isConnected: connected && !needsReconnect,
          needsReconnect: needsReconnect,
          isExpired:
              settings.anilistAccessToken.trim().isNotEmpty &&
              (settings.anilistExpiresAt?.isAfter(DateTime.now()) == false),
          onSync: connected
              ? () async {
                  await ref
                      .read(trackerSyncCoordinatorProvider)
                      .recheckAniListSession();
                  if (context.mounted) {
                    invalidateAniListLibraryProviders(ref.invalidate);
                  }
                }
              : null,
          onSignIn: connected && !needsReconnect
              ? null
              : () => loginAniList(context, ref),
          onSignOut: connected
              ? () async {
                  await controller.disconnectAniList();
                  invalidateAniListLibraryProviders(ref.invalidate);
                }
              : null,
        ),
        // Saved accounts
        for (final AniListSavedAccount account in saved) ...<Widget>[
          const SizedBox(height: AppSpacing.xl),
          _AccountCard(
            name: account.viewerName,
            avatarUrl: account.avatarUrl,
            isActive: false,
            isConnected: account.isValid,
            isExpired:
                account.accessToken.trim().isNotEmpty &&
                !account.expiresAt.isAfter(DateTime.now()),
            onSwitch: () async {
              await controller.switchAniListAccount(account);
              invalidateAniListLibraryProviders(ref.invalidate);
            },
            onRemove: () => controller.removeAniListAccount(account.viewerId),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        OutlinedButton.icon(
          onPressed: () => loginAniList(context, ref),
          icon: const Icon(Icons.add_rounded),
          label: Text(context.t('Add account')),
        ),
      ],
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.name,
    required this.avatarUrl,
    required this.isActive,
    required this.isConnected,
    required this.isExpired,
    this.needsReconnect = false,
    this.onSync,
    this.onSignIn,
    this.onSignOut,
    this.onSwitch,
    this.onRemove,
  });

  final String name;
  final String? avatarUrl;
  final bool isActive;
  final bool isConnected;
  final bool isExpired;
  final bool needsReconnect;
  final VoidCallback? onSync;
  final VoidCallback? onSignIn;
  final VoidCallback? onSignOut;
  final VoidCallback? onSwitch;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        CircleAvatar(
          radius: 22,
          backgroundColor: Theme.of(
            context,
          ).colorScheme.surfaceContainerHighest,
          backgroundImage: avatarUrl != null
              ? CachedNetworkImageProvider(avatarUrl!)
              : null,
          child: avatarUrl == null
              ? Icon(
                  Icons.person_rounded,
                  size: 22,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                )
              : null,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText(name, style: Theme.of(context).textTheme.titleMedium),
              Text(
                context.t(
                  needsReconnect
                      ? 'Reconnect AniList to sync episode progress.'
                      : isConnected
                      ? (isActive ? 'Connected' : 'Saved')
                      : (isExpired ? 'Expired' : 'Not connected'),
                ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: isConnected ? AppColors.success : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: AppSpacing.xs,
          children: <Widget>[
            if (onSignIn != null)
              FilledButton.icon(
                onPressed: onSignIn,
                icon: const Icon(Icons.login_rounded, size: 18),
                label: Text(context.t(kIsWeb ? 'Connect' : 'Sign in')),
              ),
            if (onSync != null)
              IconButton(
                onPressed: onSync,
                icon: const Icon(Icons.sync_rounded),
                tooltip: 'Sync',
              ),
            if (onSwitch != null)
              OutlinedButton(
                onPressed: onSwitch,
                child: Text(context.t('Switch')),
              ),
            if (onSignOut != null)
              IconButton(
                onPressed: onSignOut,
                icon: const Icon(Icons.logout_rounded),
                tooltip: 'Sign out',
              ),
            if (onRemove != null)
              IconButton(
                onPressed: onRemove,
                icon: const Icon(Icons.delete_outline_rounded),
                tooltip: 'Remove',
              ),
          ],
        ),
      ],
    );
  }
}

class _AppearanceSection extends StatelessWidget {
  const _AppearanceSection({required this.settings, required this.controller});

  final SettingsState settings;
  final SettingsController controller;

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: context.t('Appearance'),
      icon: Icons.palette_rounded,
      contentPadding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      children: <Widget>[
        _ThemeModeSelector(
          value: settings.themeMode,
          onChanged: controller.setThemeMode,
        ),
        const SizedBox(height: 14),
        SettingsRow(
          title: context.t('Accent color'),
          trailing: Wrap(
            spacing: 0,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              for (final Color color in AppColors.accentOptions)
                _AccentColorSwatch(
                  color: color,
                  selected: settings.accentColor.toARGB32() == color.toARGB32(),
                  onPressed: () => controller.setAccentColor(color),
                ),
              _AccentColorSwatch(
                custom: true,
                color: settings.accentColor,
                selected: !AppColors.accentOptions.any(
                  (Color color) =>
                      settings.accentColor.toARGB32() == color.toARGB32(),
                ),
                onPressed: () => _showAccentColorPicker(
                  context,
                  initialColor: settings.accentColor,
                  onChanged: controller.setAccentColor,
                ),
              ),
            ],
          ),
        ),
        SettingsRow(
          title: context.t('Compact mode'),
          trailing: CompactSwitch(
            value: settings.compactMode,
            onChanged: controller.setCompactMode,
          ),
        ),
        SettingsRow(
          title: context.t('Compact cards'),
          trailing: CompactSwitch(
            value: settings.compactCards,
            onChanged: controller.setCompactCards,
          ),
        ),
        SettingsRow(
          title: context.t('Startup page'),
          compact: true,
          stackBreakpoint: 330,
          trailing: DropdownButton<AppStartupPage>(
            value: settings.startupPage,
            underline: const SizedBox.shrink(),
            isExpanded: true,
            items: AppStartupPage.values
                .map(
                  (AppStartupPage page) => DropdownMenuItem<AppStartupPage>(
                    value: page,
                    child: Text(context.t(page.label)),
                  ),
                )
                .toList(),
            onChanged: (AppStartupPage? value) {
              if (value != null) controller.setStartupPage(value);
            },
          ),
        ),
      ],
    );
  }
}

Future<void> _showAccentColorPicker(
  BuildContext context, {
  required Color initialColor,
  required ValueChanged<Color> onChanged,
}) async {
  final Color? color = await showDialog<Color>(
    context: context,
    builder: (BuildContext context) {
      return _AccentColorPickerDialog(initialColor: initialColor);
    },
  );
  if (color != null) {
    onChanged(color);
  }
}

class _AccentColorSwatch extends StatelessWidget {
  const _AccentColorSwatch({
    required this.color,
    required this.selected,
    required this.onPressed,
    this.custom = false,
  });

  final Color color;
  final bool selected;
  final bool custom;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final hex = color
        .toARGB32()
        .toRadixString(16)
        .padLeft(8, '0')
        .substring(2)
        .toUpperCase();
    final label = custom
        ? context.t('Custom color')
        : context.t(switch (color) {
            AppColors.accentPurple => 'Purple',
            AppColors.accentAqua => 'Aqua',
            AppColors.accentMint => 'Mint',
            AppColors.accentRose => 'Rose',
            _ => 'Amber',
          });
    final description = custom && !selected ? label : '$label #$hex';
    final ink = color.computeLuminance() > .179 ? Colors.black : Colors.white;
    return Tooltip(
      message: description,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        selected: selected,
        label: description,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox.square(
              dimension: 44,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 36,
                  height: 36,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected
                          ? Theme.of(context).colorScheme.onSurface
                          : Colors.transparent,
                      width: 2,
                    ),
                  ),
                  child: custom && !selected
                      ? ClipOval(
                          child: CustomPaint(
                            painter: _SegmentedColorCirclePainter(
                              AppColors.accentOptions,
                            ),
                          ),
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                          child: selected
                              ? Icon(
                                  custom
                                      ? Icons.edit_rounded
                                      : Icons.check_rounded,
                                  size: 16,
                                  color: ink,
                                )
                              : null,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SegmentedColorCirclePainter extends CustomPainter {
  const _SegmentedColorCirclePainter(this.colors);

  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    final Offset center = rect.center;
    final double radius = math.min(size.width, size.height) / 2;
    final Paint paint = Paint()..style = PaintingStyle.fill;
    final Rect circle = Rect.fromCircle(center: center, radius: radius);
    final double sweep = math.pi * 2 / colors.length;
    for (int i = 0; i < colors.length; i++) {
      paint.color = colors[i];
      canvas.drawArc(
        circle,
        -math.pi / 2 + sweep * i,
        sweep + 0.01,
        true,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SegmentedColorCirclePainter oldDelegate) {
    return oldDelegate.colors != colors;
  }
}

class _AccentColorPickerDialog extends StatefulWidget {
  const _AccentColorPickerDialog({required this.initialColor});

  final Color initialColor;

  @override
  State<_AccentColorPickerDialog> createState() =>
      _AccentColorPickerDialogState();
}

class _AccentColorPickerDialogState extends State<_AccentColorPickerDialog> {
  late HSVColor _color = HSVColor.fromColor(widget.initialColor);

  Color get _selectedColor => _color.toColor().withValues(alpha: 1);

  late final _hex = TextEditingController(text: _hexColor(_selectedColor));
  bool _invalid = false;

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _adjust(HSVColor next) {
    setState(() {
      _color = next;
      _invalid = false;
      _hex.text = _hexColor(_selectedColor);
    });
  }

  void _enterColor(String value) {
    final input = value.trim();
    setState(() {
      _invalid = !RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(input);
      if (!_invalid) {
        final rgb = int.parse(input.replaceFirst('#', ''), radix: 16);
        _color = HSVColor.fromColor(Color(0xff000000 | rgb));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final Color selected = _selectedColor;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: AppRadius.all(AppRadius.xl)),
      title: Text(context.t('Custom color')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _ColorPickerArea(
                hue: _color.hue,
                saturation: _color.saturation,
                value: _color.value,
                onChanged: (double saturation, double value) {
                  _adjust(_color.withSaturation(saturation).withValue(value));
                },
              ),

              const SizedBox(height: AppSpacing.xl),

              Row(
                children: <Widget>[
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      color: selected,
                      shape: BoxShape.circle,
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: selected.withValues(alpha: 0.35),
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(width: AppSpacing.lg),

                  Expanded(
                    child: Column(
                      children: <Widget>[
                        _HueSlider(
                          value: _color.hue,
                          onChanged: (double value) {
                            setState(() {
                              _color = _color.withHue(value);
                            });
                          },
                        ),

                        const SizedBox(height: AppSpacing.md),

                        _BrightnessSlider(
                          value: _color.value,
                          color: HSVColor.fromAHSV(
                            1,
                            _color.hue,
                            _color.saturation,
                            1,
                          ).toColor(),
                          onChanged: (double value) {
                            _adjust(_color.withValue(value));
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: AppSpacing.xl),

              TextField(
                key: const ValueKey('theme-hex'),
                controller: _hex,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'HEX',
                  errorText: _invalid ? '#RRGGBB' : null,
                ),
                onChanged: _enterColor,
                onSubmitted: (_) {
                  if (!_invalid) Navigator.of(context).pop(_selectedColor);
                },
              ),
              const SizedBox(height: AppSpacing.md),
              _ColorValueFields(color: selected),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Cancel')),
        ),
        FilledButton(
          onPressed: _invalid
              ? null
              : () => Navigator.of(context).pop(selected),
          child: Text(context.t('Apply')),
        ),
      ],
    );
  }
}

class _ColorPickerArea extends StatelessWidget {
  const _ColorPickerArea({
    required this.hue,
    required this.saturation,
    required this.value,
    required this.onChanged,
  });

  final double hue;
  final double saturation;
  final double value;
  final void Function(double saturation, double value) onChanged;

  void _handlePosition(Offset localPosition, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final double nextSaturation = (localPosition.dx / size.width).clamp(
      0.0,
      1.0,
    );
    final double nextValue = (1.0 - localPosition.dy / size.height).clamp(
      0.0,
      1.0,
    );

    onChanged(nextSaturation, nextValue);
  }

  @override
  Widget build(BuildContext context) {
    final Color hueColor = HSVColor.fromAHSV(1, hue, 1, 1).toColor();

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : 460;
        const double height = 230;
        final Size areaSize = Size(width, height);

        return GestureDetector(
          onPanDown: (DragDownDetails details) {
            _handlePosition(details.localPosition, areaSize);
          },
          onPanUpdate: (DragUpdateDetails details) {
            _handlePosition(details.localPosition, areaSize);
          },
          onTapDown: (TapDownDetails details) {
            _handlePosition(details.localPosition, areaSize);
          },
          child: SizedBox(
            width: width,
            height: height,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                ClipRRect(
                  borderRadius: AppRadius.all(AppRadius.lg),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: hueColor,
                      borderRadius: AppRadius.all(AppRadius.lg),
                    ),
                    child: Stack(
                      children: <Widget>[
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.all(AppRadius.lg),
                              gradient: const LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: <Color>[
                                  Colors.white,
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.all(AppRadius.lg),
                              gradient: const LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: <Color>[
                                  Colors.transparent,
                                  Colors.black,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: AppRadius.all(AppRadius.lg),
                        border: Border.all(
                          color: Theme.of(
                            context,
                          ).colorScheme.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                    ),
                  ),
                ),

                Positioned(
                  left: (saturation * width - 10).clamp(0.0, width - 20),
                  top: ((1.0 - value) * height - 10).clamp(0.0, height - 20),
                  child: IgnorePointer(
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.45),
                            blurRadius: 10,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _HueSlider extends StatelessWidget {
  const _HueSlider({required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return _GradientSlider(
      value: value,
      max: 360,
      gradient: const LinearGradient(
        colors: <Color>[
          Color(0xFFFF0000),
          Color(0xFFFFFF00),
          Color(0xFF00FF00),
          Color(0xFF00FFFF),
          Color(0xFF0000FF),
          Color(0xFFFF00FF),
          Color(0xFFFF0000),
        ],
      ),
      onChanged: onChanged,
    );
  }
}

class _BrightnessSlider extends StatelessWidget {
  const _BrightnessSlider({
    required this.value,
    required this.color,
    required this.onChanged,
  });

  final double value;
  final Color color;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return _GradientSlider(
      value: value,
      max: 1,
      gradient: LinearGradient(colors: <Color>[Colors.black, color]),
      onChanged: onChanged,
    );
  }
}

class _GradientSlider extends StatelessWidget {
  const _GradientSlider({
    required this.value,
    required this.max,
    required this.gradient,
    required this.onChanged,
  });

  final double value;
  final double max;
  final Gradient gradient;
  final ValueChanged<double> onChanged;

  void _handlePosition(Offset localPosition, double width) {
    if (width <= 0) return;
    final double next = (localPosition.dx / width * max).clamp(0.0, max);
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : 260;
        final double normalized = max == 0 ? 0 : (value / max).clamp(0.0, 1.0);

        return GestureDetector(
          onPanDown: (DragDownDetails details) {
            _handlePosition(details.localPosition, width);
          },
          onPanUpdate: (DragUpdateDetails details) {
            _handlePosition(details.localPosition, width);
          },
          onTapDown: (TapDownDetails details) {
            _handlePosition(details.localPosition, width);
          },
          child: SizedBox(
            height: 28,
            width: width,
            child: Stack(
              alignment: Alignment.centerLeft,
              clipBehavior: Clip.none,
              children: <Widget>[
                Container(
                  height: 12,
                  decoration: BoxDecoration(
                    gradient: gradient,
                    borderRadius: AppRadius.all(99),
                    border: Border.all(
                      color: Theme.of(
                        context,
                      ).colorScheme.outlineVariant.withValues(alpha: 0.35),
                    ),
                  ),
                ),
                Positioned(
                  left: (normalized * width - 11).clamp(0.0, width - 22),
                  child: IgnorePointer(
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ColorValueFields extends StatelessWidget {
  const _ColorValueFields({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    final int r = (color.r * 255).round();
    final int g = (color.g * 255).round();
    final int b = (color.b * 255).round();

    return Row(
      children: <Widget>[
        Expanded(
          child: _ColorValueBox(label: 'R', value: r.toString()),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: _ColorValueBox(label: 'G', value: g.toString()),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: _ColorValueBox(label: 'B', value: b.toString()),
        ),
        const SizedBox(width: AppSpacing.sm),
        const Expanded(
          child: _ColorValueBox(label: 'A', value: '100%'),
        ),
      ],
    );
  }
}

class _ColorValueBox extends StatelessWidget {
  const _ColorValueBox({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;

    return Column(
      children: <Widget>[
        AppText(
          label,
          style: textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w800,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.42),
            borderRadius: AppRadius.all(AppRadius.sm),
            border: Border.all(
              color: Theme.of(
                context,
              ).colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

String _hexColor(Color color) {
  final int rgb = color.toARGB32() & 0x00FFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

class _ThemeModeSelector extends StatelessWidget {
  const _ThemeModeSelector({required this.value, required this.onChanged});

  final AppThemeMode value;
  final ValueChanged<AppThemeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.t('Theme mode'), style: theme.textTheme.bodyLarge),
        const SizedBox(height: 9),
        LayoutBuilder(
          builder: (context, box) {
            final columns =
                box.maxWidth >= 288 &&
                    MediaQuery.textScalerOf(context).scale(14) < 20
                ? 4
                : 2;
            final width = (box.maxWidth - (columns - 1) * 8) / columns;
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final mode in AppThemeMode.values)
                  SizedBox(
                    width: width,
                    child: Semantics(
                      button: true,
                      selected: mode == value,
                      child: Material(
                        color: mode == value
                            ? theme.colorScheme.surfaceContainerHigh
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(11),
                        child: InkWell(
                          onTap: () => onChanged(mode),
                          borderRadius: BorderRadius.circular(11),
                          child: Padding(
                            padding: const EdgeInsets.all(5),
                            child: Column(
                              children: [
                                _AppearancePreview(mode: mode),
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    if (mode == value) ...[
                                      Icon(
                                        Icons.check_rounded,
                                        size: 13,
                                        color: theme.colorScheme.primary,
                                      ),
                                      const SizedBox(width: 2),
                                    ],
                                    Flexible(
                                      child: Text(
                                        context.t(mode.labelKey),
                                        textAlign: TextAlign.center,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              fontWeight: mode == value
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _AppearancePreview extends StatelessWidget {
  const _AppearancePreview({required this.mode});
  final AppThemeMode mode;
  @override
  Widget build(BuildContext context) {
    Widget sample(bool light, bool oled) {
      final base = light
          ? const Color(0xFFE4E6EB)
          : oled
          ? Colors.black
          : const Color(0xFF282A30);
      final pane = light
          ? Colors.white
          : oled
          ? const Color(0xFF171719)
          : const Color(0xFF393C43);
      final ink = light ? const Color(0xFF9299A4) : const Color(0xFF969AA3);
      return ColoredBox(
        color: base,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 7, 0, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 6,
                decoration: BoxDecoration(
                  color: pane,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(2),
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FractionallySizedBox(
                      widthFactor: .52,
                      child: Container(height: 3, color: ink),
                    ),
                    const SizedBox(height: 5),
                    Expanded(
                      child: Row(
                        children: [
                          for (int i = 0; i < 3; i++)
                            Expanded(
                              child: Container(
                                margin: const EdgeInsets.only(right: 3),
                                decoration: BoxDecoration(
                                  color: pane,
                                  borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(2),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: 39,
          child: mode == AppThemeMode.system
              ? Row(
                  children: [
                    Expanded(child: sample(true, false)),
                    Expanded(child: sample(false, false)),
                  ],
                )
              : sample(mode == AppThemeMode.light, mode == AppThemeMode.oled),
        ),
      ),
    );
  }
}

class _PlayerEngineSection extends ConsumerWidget {
  const _PlayerEngineSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlayerSettings settings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
    final PlayerSettingsController controller = ref.read(
      playerSettingsProvider.notifier,
    );
    final List<PlayerBackend> backends = availablePlayerBackends();
    final PlayerBackend selectedBackend = visiblePlayerBackend(
      settings.playerBackend,
    );
    return SettingsSection(
      title: context.t('Player'),
      icon: Icons.smart_display_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('Playback engine'),
          subtitle:
              '${context.t(selectedBackend.description)} ${context.t('Applies on the next stream open.')}',
          trailing: DropdownButton<PlayerBackend>(
            value: selectedBackend,
            items: backends
                .map(
                  (PlayerBackend backend) => DropdownMenuItem<PlayerBackend>(
                    value: backend,
                    child: Text(context.t(backend.title)),
                  ),
                )
                .toList(growable: false),
            onChanged: (PlayerBackend? value) {
              if (value != null) {
                controller.setPlayerBackend(value);
              }
            },
          ),
        ),
        SettingsRow(
          title: context.t('Player progress preview'),
          subtitle: context.t(
            'Show thumbnail previews while seeking. Turn off to save data.',
          ),
          trailing: CompactSwitch(
            value: settings.seekPreviewsEnabled,
            onChanged: controller.setSeekPreviewsEnabled,
          ),
        ),
        if (settings.seekPreviewsEnabled)
          SettingsRow(
            title: context.t('Seek previews'),
            subtitle: context.t(settings.seekPreviewMode.description),
            trailing: DropdownButton<SeekPreviewMode>(
              value: settings.seekPreviewMode,
              items: SeekPreviewMode.values
                  .map(
                    (SeekPreviewMode mode) => DropdownMenuItem<SeekPreviewMode>(
                      value: mode,
                      child: Text(context.t(mode.title)),
                    ),
                  )
                  .toList(growable: false),
              onChanged: (SeekPreviewMode? value) {
                if (value != null) controller.setSeekPreviewMode(value);
              },
            ),
          ),
        SettingsRow(
          title: context.t('Horizontal swipe seeking'),
          subtitle: context.t('Drag horizontally across the player to seek.'),
          trailing: CompactSwitch(
            value: settings.horizontalSwipeSeekEnabled,
            onChanged: controller.setHorizontalSwipeSeekEnabled,
          ),
        ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS)
          SettingsRow(
            title: context.t('Use the entire display in fullscreen'),
            subtitle: context.t(
              'Fill the area beside the camera. Uses the current desktop. Pinch to fit the video.',
            ),
            trailing: CompactSwitch(
              value: settings.macosEdgeToEdgeFullscreen,
              onChanged: controller.setMacosEdgeToEdgeFullscreen,
            ),
          ),
        const PlayerDiagnosticsControls(contentPadding: EdgeInsets.zero),
      ],
    );
  }
}

class _LanguageSection extends StatelessWidget {
  const _LanguageSection({
    required this.settings,
    required this.controller,
    required this.showMetadataLanguage,
  });

  final SettingsState settings;
  final SettingsController controller;
  final bool showMetadataLanguage;

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: context.t('Language'),
      icon: Icons.language_rounded,
      topSpacing: 0,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.xs,
      ),
      children: <Widget>[
        SettingsRow(
          title: context.t('App language'),
          compact: true,
          stackBreakpoint: 330,
          trailing: _LanguageDropdown(
            value: settings.appLocale,
            onChanged: controller.setAppLocale,
          ),
        ),
        if (!showMetadataLanguage && !settings.hasAniListSession)
          SettingsRow(
            title: context.t('Title language'),
            compact: true,
            stackBreakpoint: 330,
            trailing: DropdownButton<String>(
              value: switch (settings.anilistTitleLanguage) {
                'ENGLISH' ||
                'NATIVE' ||
                'RUSSIAN' => settings.anilistTitleLanguage,
                _ => 'ROMAJI',
              },
              isExpanded: true,
              underline: const SizedBox.shrink(),
              items: [
                for (final (value, label) in const [
                  ('ROMAJI', 'Romaji'),
                  ('ENGLISH', 'English'),
                  ('NATIVE', 'Native'),
                  ('RUSSIAN', 'Russian (Shikimori)'),
                ])
                  DropdownMenuItem(
                    value: value,
                    child: Text(
                      context.t(label),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value != null) controller.setAniListTitleLanguage(value);
              },
            ),
          ),
        if (showMetadataLanguage) ...<Widget>[
          SettingsRow(
            title: context.t('Metadata language'),
            compact: true,
            subtitle: context.t('Controls titles and overviews from TMDB.'),
            trailing: _LanguageDropdown(
              value: settings.metadataLocale,
              onChanged: controller.setMetadataLocale,
            ),
          ),
        ],
      ],
    );
  }
}

class _LanguageDropdown extends StatelessWidget {
  const _LanguageDropdown({required this.value, required this.onChanged});

  final Locale? value;
  final ValueChanged<Locale?> onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButton<Locale?>(
      underline: const SizedBox.shrink(),
      isExpanded: true,
      value: value,
      hint: Text(context.t('System')),
      items: <DropdownMenuItem<Locale?>>[
        DropdownMenuItem<Locale?>(
          value: null,
          child: Text(context.t('System')),
        ),
        ...SupportedLanguages.all.map(
          (SupportedLanguage language) => DropdownMenuItem<Locale?>(
            value: language.locale,
            child: Text(
              '${context.t(language.labelKey)} · ${language.nativeName}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
      onChanged: onChanged,
    );
  }
}

String _formatCacheBytes(int bytes) {
  final double mb = bytes / (1024 * 1024);
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
  return '${mb.toStringAsFixed(1)} MB';
}

final _cacheSizeProvider = FutureProvider.autoDispose<String>((Ref ref) async {
  if (kIsWeb) return '—';
  try {
    final MetadataCacheStore metadataCache = ref.watch(
      metadataCacheStoreProvider,
    );
    await metadataCache.enforceCachePolicy();
    await miruShinArtworkCacheManager.enforceCachePolicy();
    final int bytes =
        await miruShinArtworkCacheManager.cacheSizeBytes() +
        await metadataCache.cacheSizeBytes();
    return _formatCacheBytes(bytes);
  } catch (_) {
    return '—';
  }
});

final _downloadsSizeProvider = FutureProvider.autoDispose<String>((ref) async {
  ref.watch(downloadsProvider);
  final int bytes = await ref.read(downloadStoreProvider).totalSizeBytes();
  return _formatDownloadSize(bytes);
});

String _formatDownloadSize(int bytes) {
  if (bytes <= 0) return '0 B';
  const List<String> units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  double size = bytes.toDouble();
  int unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit += 1;
  }
  final int decimals = (size >= 100 || unit == 0) ? 0 : 1;
  return '${size.toStringAsFixed(decimals)} ${units[unit]}';
}

final _backupInventory = FutureProvider.autoDispose<List<String>>((ref) {
  ref.watch(drivePreferencesRevisionProvider);
  ref.watch(downloadsProvider);
  return DownloadInventory.otherDevices();
});

class _DownloadsSection extends ConsumerWidget {
  const _DownloadsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final int episodeCount = ref.watch(downloadsProvider).length;
    final inventory = ref.watch(_backupInventory).value ?? const <String>[];
    final String sizeLabel = ref
        .watch(_downloadsSizeProvider)
        .when(data: (String s) => s, loading: () => '…', error: (_, _) => '—');
    return SettingsSection(
      title: context.t('Downloads'),
      icon: Icons.download_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('Downloaded episodes'),
          subtitle: '$episodeCount · $sizeLabel',
          trailing: FilledButton(
            onPressed: episodeCount == 0
                ? null
                : () => _confirmDeleteAllDownloads(context, ref),
            child: Text(context.t('Delete all')),
          ),
        ),
        if (inventory.isNotEmpty)
          SettingsRow(
            title: context.t('Download history from other devices'),
            subtitle: context.t(
              'References only. Download again on this device to play offline.',
            ),
            trailing: TextButton(
              child: Text('${inventory.length} ›'),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: Text(context.t('Download history from other devices')),
                  content: SizedBox(
                    width: 400,
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: inventory.length,
                      itemBuilder: (_, index) {
                        final fields = inventory[index].split('.');
                        return ListTile(
                          title: Text(
                            '${fields[0].toUpperCase()} #${fields[2]} · ${context.t(fields[1])}',
                          ),
                          subtitle: Text(
                            '${context.t("Season")} ${fields[3]} · ${context.t(fields[1] == "manga" ? "Chapter" : "Episode")} ${fields.skip(4).join(".")}',
                          ),
                        );
                      },
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(context.t("Close")),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

Future<void> _confirmDeleteAllDownloads(
  BuildContext context,
  WidgetRef ref,
) async {
  final bool? ok = await showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => AlertDialog(
      title: Text(context.t('Delete all')),
      content: Text(
        context.t('Remove every downloaded video from this device?'),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(context.t('Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(context.t('Delete')),
        ),
      ],
    ),
  );
  if (ok != true) return;
  await ref.read(downloadsProvider.notifier).deleteAll();
  ref.invalidate(_downloadsSizeProvider);
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.t('Downloads deleted'))));
  }
}

class _BackupSection extends ConsumerStatefulWidget {
  const _BackupSection();

  @override
  ConsumerState<_BackupSection> createState() => _BackupSectionState();
}

class _BackupSectionState extends ConsumerState<_BackupSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: context.t('Data & backup'),
      icon: Icons.settings_backup_restore_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('Full MiruShin backup'),
          subtitle: context.t(
            'Saves app settings, player preferences, library progress, and addons. Account sessions, source cookies, and downloaded videos stay on this device.',
          ),
          fullWidthTrailing: true,
          trailing: _busy
              ? const Center(
                  child: SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: <Widget>[
                    OutlinedButton.icon(
                      onPressed: _exportBackup,
                      icon: const Icon(Icons.upload_file_rounded),
                      label: Text(context.t('Export config')),
                    ),
                    FilledButton.icon(
                      onPressed: _importBackup,
                      icon: const Icon(Icons.download_rounded),
                      label: Text(context.t('Import config')),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Future<void> _exportBackup() async {
    final bool confirmed =
        await _confirmBackupAction(
          title: 'Export full backup?',
          message:
              'This backup contains app settings, library data, and addons. Sign in separately on the device where you restore it.',
          action: 'Export',
        ) ??
        false;
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      final MiruShinBackupService service =
          await MiruShinBackupService.create();
      final String json = await service.createBackupJson();
      if (!mounted) return;
      final String? path = await saveMiruShinBackupJson(context, json);
      if (!mounted) return;
      final String message = path == null
          ? context.t('Backup export cancelled')
          : path.isEmpty
          ? context.t('Backup exported')
          : context.tf('Backup saved to {path}', <String, Object?>{
              'path': path,
            });
      _showBackupMessage(message);
    } on Object catch (error) {
      if (mounted) {
        _showBackupMessage(
          context.tf('Backup export failed: {error}', <String, Object?>{
            'error': error,
          }),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importBackup() async {
    setState(() => _busy = true);
    try {
      final String? raw = await pickMiruShinBackupJson();
      if (!mounted) return;
      if (raw == null) {
        _showBackupMessage(context.t('Backup import cancelled'));
        return;
      }
      final bool confirmed =
          await _confirmBackupAction(
            title: 'Import full backup?',
            message:
                'Importing replaces this device\'s saved MiruShin settings, local library state, and addons. Saved passwords, account sessions and site cookies are skipped. Sign in separately.',
            action: 'Import',
          ) ??
          false;
      if (!confirmed || !mounted) return;

      final MiruShinBackupService service =
          await MiruShinBackupService.create();
      await service.importBackupJson(raw);
      if (!mounted) return;
      _refreshRestoredState(ref);
      _showBackupMessage(
        context.t(
          'Backup restored. Restart MiruShin to apply every restored page state.',
        ),
      );
    } on Object catch (error) {
      if (mounted) {
        _showBackupMessage(
          context.tf('Backup import failed: {error}', <String, Object?>{
            'error': error,
          }),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _confirmBackupAction({
    required String title,
    required String message,
    required String action,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.t(title)),
        content: Text(context.t(message)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.t(action)),
          ),
        ],
      ),
    );
  }

  void _showBackupMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}

void _refreshRestoredState(WidgetRef ref) {
  ref.invalidate(settingsProvider);
  ref.invalidate(catalogModeProvider);
  ref.invalidate(playerSettingsProvider);
  ref.invalidate(localLibraryProvider);
  ref.invalidate(downloadSettingsProvider);
  ref.invalidate(addonSourcesProvider);
  ref.invalidate(addonCatalogProvider);
  ref.invalidate(soraAddonsProvider);
  ref.invalidate(watchPartyConnectionSettingsProvider);
  ref.invalidate(aniListUserSettingsProvider);
  ref.invalidate(trackerAnimeListProvider);
  invalidateAniListLibraryProviders(ref.invalidate);
}

class _CacheSection extends ConsumerWidget {
  const _CacheSection({required this.settings, required this.controller});

  final SettingsState settings;
  final SettingsController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String cacheSizeLabel = ref
        .watch(_cacheSizeProvider)
        .when(data: (String s) => s, loading: () => '…', error: (_, _) => '—');
    return SettingsSection(
      title: context.t('Cache'),
      icon: Icons.storage_rounded,
      children: <Widget>[
        SettingsRow(
          title: context.t('Cache limit'),
          subtitle:
              '${context.t('Applies to memory, artwork, and metadata cache.')} ${context.t('Current')}: $cacheSizeLabel',
          trailing: DropdownButton<int>(
            value: settings.cacheLimitMb,
            items: const <int>[256, 512, 1024, 2048, 4096, 8192]
                .map(
                  (int value) => DropdownMenuItem<int>(
                    value: value,
                    child: Text(
                      value >= 1024 ? '${value ~/ 1024} GB' : '$value MB',
                    ),
                  ),
                )
                .toList(growable: false),
            onChanged: (int? value) async {
              if (value != null) {
                controller.setCacheLimitMb(value);
                final MetadataCacheStore metadataCache = ref.read(
                  metadataCacheStoreProvider,
                );
                configureMiruShinArtworkCache(
                  maxCacheBytes: value * 1024 * 1024,
                  retention: settings.cacheRetention.duration,
                  otherCacheSizeBytes: metadataCache.cacheSizeBytes,
                );
                await metadataCache.enforceCachePolicy();
                await miruShinArtworkCacheManager.enforceCachePolicy();
                ref.invalidate(_cacheSizeProvider);
              }
            },
          ),
        ),
        SettingsRow(
          title: context.t('Cache retention'),
          subtitle: context.t(
            'Cached details and artwork unused for longer than this are removed.',
          ),
          trailing: DropdownButton<CacheRetention>(
            value: settings.cacheRetention,
            items: CacheRetention.values
                .map(
                  (CacheRetention value) => DropdownMenuItem<CacheRetention>(
                    value: value,
                    child: Text(context.t(value.labelKey)),
                  ),
                )
                .toList(growable: false),
            onChanged: (CacheRetention? value) async {
              if (value == null) return;
              controller.setCacheRetention(value);
              final MetadataCacheStore metadataCache = ref.read(
                metadataCacheStoreProvider,
              );
              configureMiruShinArtworkCache(
                maxCacheBytes: settings.cacheLimitMb * 1024 * 1024,
                retention: value.duration,
                otherCacheSizeBytes: metadataCache.cacheSizeBytes,
              );
              await metadataCache.enforceCachePolicy();
              await miruShinArtworkCacheManager.enforceCachePolicy();
              _clearMetadataProviders(ref);
              ref.invalidate(_cacheSizeProvider);
            },
          ),
        ),
        SettingsRow(
          title: context.t('Clear cache'),
          subtitle: context.t('Clears image and metadata cache from disk.'),
          trailing: FilledButton(
            onPressed: () => _clearAppCache(context, ref),
            child: Text(context.t('Clear cache')),
          ),
        ),
      ],
    );
  }
}

Future<void> _clearAppCache(BuildContext context, WidgetRef ref) async {
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
  await clearMiruShinArtworkCache();
  // Also remove images written by MiruShin versions that used the package's
  // legacy default cache before the dedicated artwork cache was introduced.
  await DefaultCacheManager().emptyCache();
  // Other plugins can own active transfers and database files in the
  // temporary directory. Only named artwork and metadata stores are ours.
  await _clearMetadataStores(ref);
  _clearMetadataProviders(ref);
  ref.invalidate(_cacheSizeProvider);
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.t('Cache cleared'))));
  }
}

void _clearMetadataProviders(WidgetRef ref) {
  ref.invalidate(activeCatalogRepositoryProvider);
  ref.invalidate(metadataRepositoryProvider);
  ref.invalidate(boardRailsProvider);
  ref.invalidate(discoveryMetadataProvider);
  ref.invalidate(mediaDetailsProvider);
  ref.invalidate(calendarItemsProvider);
  invalidateAniListLibraryProviders(ref.invalidate);
}

Future<void> _clearMetadataStores(WidgetRef ref) async {
  final MetadataCacheStore store = ref.read(metadataCacheStoreProvider);
  await store.removeByPrefix('tmdb');
  await store.removeByPrefix('anilist');
  await RussianCatalogCache.shared.clear();
  await store.removeByPrefix(RussianCatalogCache.key);
}

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: context.t('About'),
      icon: Icons.info_rounded,
      children: <Widget>[
        SettingsRow(
          title: AppConstants.appName,
          subtitle: [
            context.t('app_tagline'),
            context.t(
              'Discover movies, shows, anime and manga. Track your library and use sources you choose.',
            ),
          ].join('\n'),
        ),
        SettingsRow(
          title: context.t('App version'),
          subtitle:
              '${AppConstants.appVersion} · ${DistributionProfile.current.name}',
        ),
        SettingsRow(title: context.t('Developer'), subtitle: 'emp0ry'),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final (label, url) in [
              ('Official website', AppConstants.appWebsiteUrl),
              ('Web app', 'https://mirushin.emp0ry.com/app'),
              ('GitHub', 'https://github.com/emp0ry/MiruShin'),
              (
                'Report a bug',
                'https://github.com/emp0ry/MiruShin/issues/new/choose',
              ),
              ('Contact support', 'mailto:support@emp0ry.com'),
              (
                'GPL-3.0',
                'https://github.com/emp0ry/MiruShin/blob/main/LICENSE',
              ),
              ('Privacy Policy', 'https://mirushin.emp0ry.com/privacy'),
              ('Terms of Use', 'https://mirushin.emp0ry.com/terms'),
              ('Content Policy', 'https://mirushin.emp0ry.com/content-policy'),
              ('Legal notices', 'https://mirushin.emp0ry.com/legal'),
              (
                'Account deletion',
                'https://mirushin.emp0ry.com/account-deletion',
              ),
            ])
              TextButton(
                onPressed: () async {
                  final opened = await openExternalUrl(url);
                  if (!opened && context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: SelectableText(url)));
                  }
                },
                child: Text(context.t(label)),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ThirdPartyLicenses(),
                ),
              ),
              child: Text(context.t('Third-party licenses')),
            ),
          ],
        ),
        const Divider(height: AppSpacing.xl),
        const _TmdbAttribution(),
      ],
    );
  }
}

class _TmdbAttribution extends StatelessWidget {
  const _TmdbAttribution();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const logoWidth = 48.0;
    const leadingWidth = logoWidth + 2 * AppSpacing.sm + AppSpacing.md;
    final logo = Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: const Color(0xFF032541),
        borderRadius: AppRadius.all(AppRadius.md),
      ),
      child: Image.asset(
        'assets/icons/tmdb.png',
        width: logoWidth,
        height: 35,
        fit: BoxFit.contain,
        semanticLabel: 'The Movie Database',
      ),
    );
    final notice = Text(
      context.t(AppConstants.tmdbAttribution),
      style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep enough room for a short line of text beside the logo.
        final em = MediaQuery.textScalerOf(
          context,
        ).scale(theme.textTheme.bodyMedium?.fontSize ?? 14);
        if (constraints.maxWidth - leadingWidth < 13 * em) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.sm,
            children: [logo, notice],
          );
        }
        return Row(
          spacing: AppSpacing.md,
          children: [
            logo,
            Expanded(child: notice),
          ],
        );
      },
    );
  }
}
