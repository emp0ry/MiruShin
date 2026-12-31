import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/url_opener.dart';
import '../application/ios_updates.dart';
import '../application/update_install_controller.dart';
import '../domain/ios_update_models.dart';
import '../domain/update_models.dart';

String _detected(BuildContext context, IosDetection detection) => context.t(
  detection.owners.length > 1
      ? 'Conflicting signals'
      : detection.detected?.label ?? 'Unknown',
);

String iosMethodLabel(BuildContext context, IosUpdatePlan plan) =>
    plan.method == IosMethod.automatic
    ? context.tf('Automatic ({method})', {
        'method': _detected(context, plan.detection),
      })
    : context.t(plan.method.label);

Future<T?> _sheet<T>(
  BuildContext context,
  String title,
  List<Widget> Function(BuildContext) content,
) => showModalBottomSheet<T>(
  context: context,
  useSafeArea: true,
  showDragHandle: true,
  isScrollControlled: true,
  constraints: BoxConstraints(
    maxHeight: MediaQuery.sizeOf(context).height * .82,
    maxWidth: 540,
  ),
  builder: (ctx) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: Theme.of(ctx).textTheme.titleLarge),
          const SizedBox(height: 12),
          ...content(ctx),
        ],
      ),
    ),
  ),
);

Future<void> _choose(WidgetRef ref, IosUpdatePlan plan) async {
  final context = ref.context;
  final method = await _sheet<IosMethod>(
    context,
    context.t('Update method'),
    (ctx) => [
      for (final item in IosMethod.values)
        if (plan.allows(item))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            selected: item == plan.method,
            selectedColor: Theme.of(ctx).colorScheme.primary,
            title: Text(
              item == IosMethod.automatic
                  ? ctx.tf('Automatic ({method})', {
                      'method': _detected(ctx, plan.detection),
                    })
                  : ctx.t(item.label),
            ),
            trailing: item == plan.method
                ? const Icon(Icons.check_rounded)
                : null,
            onTap: () => Navigator.pop(ctx, item),
          ),
    ],
  );
  if (!context.mounted || method == null) return;
  try {
    await selectIosMethod(ref, method);
  } catch (_) {
    if (context.mounted) _message(context, 'Could not save update method.');
  }
}

void _message(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(context.t(text))));
}

const _evidenceLabels = {
  'lcEnvironment': 'LiveContainer environment',
  'lcBundle': 'LiveContainer guest metadata',
  'trollStore': 'TrollStore ownership marker',
  'trollStoreLite': 'TrollStore Lite ownership marker',
  'altIdentifier': 'Original AltStore identifier',
  'altStore': 'AltStore signing metadata',
  'sideStore': 'SideStore signing metadata',
  'renamed': 'Modified bundle identifier',
};

Future<void> _details(WidgetRef ref, IosUpdatePlan plan) async {
  final d = plan.detection;
  final refresh = await _sheet<bool>(
    ref.context,
    ref.context.t('Detection details'),
    (ctx) => [
      Text('${_detected(ctx, d)} · ${ctx.t(d.confidence)} · iOS ${d.os}'),
      for (final signal in d.evidence)
        if (_evidenceLabels.containsKey(signal))
          Text('• ${ctx.t(_evidenceLabels[signal]!)}'),
      const SizedBox(height: 16),
      Text(
        ctx.t('Available URL handlers'),
        style: Theme.of(ctx).textTheme.titleSmall,
      ),
      Text(
        d.available.isEmpty ? ctx.t('None detected') : d.available.join(', '),
      ),
      const SizedBox(height: 8),
      Text(
        ctx.t(
          'A URL handler does not prove ownership. Apple Magnifier shares the TrollStore link.',
        ),
        style: Theme.of(ctx).textTheme.bodySmall,
      ),
      const SizedBox(height: 12),
      FilledButton.tonalIcon(
        onPressed: () => Navigator.pop(ctx, true),
        icon: const Icon(Icons.refresh_rounded),
        label: Text(ctx.t('Re-detect')),
      ),
    ],
  );
  if (refresh == true && ref.context.mounted) {
    ref.invalidate(iosDetectionProvider);
  }
}

/// A single row remains visible even without a pending release.
class IosUpdateMethodRow extends ConsumerWidget {
  const IosUpdateMethodRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final installer = ref.watch(iosUpdateInstallerProvider);
    if (installer == null) return const SizedBox.shrink();
    final value = ref.watch(iosPlanProvider);
    final plan = value.asData?.value;
    if (plan == null) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(
          context.t(
            value.hasError ? 'Detection unavailable' : 'Checking installation…',
          ),
        ),
        trailing: value.hasError
            ? IconButton(
                tooltip: context.t('Re-detect'),
                icon: const Icon(Icons.refresh_rounded),
                onPressed: () => ref.invalidate(iosDetectionProvider),
              )
            : null,
      );
    }
    final busy = ref.watch(
      updateInstallControllerProvider.select((s) => s.isBusy),
    );
    final detection = plan.detection;
    if (!installer.independent || detection.managed) {
      const id = String.fromEnvironment('MIRUSHIN_APP_STORE_ID');
      const invitation = String.fromEnvironment('MIRUSHIN_TESTFLIGHT_CODE');
      final destination = switch (detection.distributor) {
        'appStore' when RegExp(r'^[1-9]\d*$').hasMatch(id) =>
          'https://apps.apple.com/app/id$id',
        'testFlight' when RegExp(r'^[a-zA-Z0-9]{8}$').hasMatch(invitation) =>
          'https://testflight.apple.com/join/$invitation',
        _ => null,
      };
      final label = switch (detection.distributor) {
        'testFlight' => 'TestFlight',
        'appStore' => 'App Store',
        'marketplace' || 'web' => 'Original distributor',
        _ =>
          DistributionProfile.current == DistributionProfile.appleAppStore
              ? 'App Store / TestFlight'
              : 'Original distributor',
      };
      return ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(context.t('App updates')),
        subtitle: Text(
          context.tf('Managed by {method}', {'method': context.t(label)}),
        ),
        trailing: destination != null
            ? IconButton(
                icon: const Icon(Icons.open_in_new_rounded),
                tooltip: label,
                onPressed: () => openExternalUrl(destination),
              )
            : null,
      );
    }
    return Row(
      children: [
        Expanded(
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('Update method')),
            subtitle: Text(
              iosMethodLabel(context, plan),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            trailing: const Icon(Icons.expand_more_rounded),
            onTap: busy ? null : () => _choose(ref, plan),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.info_outline_rounded, size: 20),
          tooltip: context.t('Detection details'),
          onPressed: busy ? null : () => _details(ref, plan),
        ),
      ],
    );
  }
}

enum _Action { remote, export, method, backup, copy, source, release }

/// Both the startup card and Settings use this confirmation. No scheme is
/// launched by discovery, preference changes or resuming the application.
Future<bool> showIosUpdate(WidgetRef ref, UpdateInfo update) async {
  final context = ref.context;
  final plan = ref.read(iosPlanProvider).asData?.value;
  final asset = selectIosUpdateAsset(update);
  if (plan == null || plan.detection.managed || asset == null) return false;
  final method = plan.effective;
  final remote = plan.handoff(update) != null;
  final guest = plan.detection.guest || method.guest;
  final mismatch = plan.mismatch || plan.detection.owners.length > 1;
  final warning = guest
      ? 'Replace the existing MiruShin guest in the same LiveContainer and keep its data container. Do not install a new copy.'
      : 'Update the existing app without deleting it. Keep the same signing account, bundle ID, widget extension and App Group.';
  final action = await _sheet<_Action>(context, 'MiruShin ${update.versionLabel}', (
    ctx,
  ) {
    Widget option(IconData icon, String text, _Action action) => ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 20),
      title: Text(ctx.t(text)),
      onTap: () => Navigator.pop(ctx, action),
    );
    return [
      Text(
        [
          iosMethodLabel(ctx, plan),
          '${(asset.size / 1000000).ceil()} MB',
          if (update.iosMinimum != null) 'iOS ${update.iosMinimum}+',
        ].join(' · '),
        style: Theme.of(ctx).textTheme.titleSmall,
      ),
      const SizedBox(height: 8),
      Text(ctx.t(warning)),
      if (mismatch || plan.detection.evidence.contains('renamed'))
        Text(
          ctx.t(
            'Changing signers can break access to your data. Export your library and settings separately. Sign-ins, cookies and downloads are excluded.',
          ),
          style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
            color: Theme.of(ctx).colorScheme.error,
          ),
        ),
      if (method.troll && remote)
        Text(
          ctx.t(
            'If Magnifier opens, save the IPA and import it in the original installer.',
          ),
        ),
      if (method == IosMethod.sideStore)
        Text(ctx.t('Check your SideStore VPN and pairing before installing.')),
      if (method == IosMethod.altStore)
        Text(ctx.t('Connect to AltServer before installing.')),
      if (method == IosMethod.appSync)
        Text(
          ctx.t(
            'Import the saved IPA with your existing AppSync-compatible installer.',
          ),
        ),
      if (!remote && method.scheme(plan.detection.available) != null)
        Text(
          ctx.t(
            'Direct installation unavailable. Save the verified IPA and use your original installer.',
          ),
        ),
      if (remote) ...[
        const SizedBox(height: 8),
        Text(
          ctx.t(
            'Your installer will download the IPA. MiruShin can verify the file only when you save or share it.',
          ),
          style: Theme.of(ctx).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: () => Navigator.pop(ctx, _Action.remote),
          icon: const Icon(Icons.open_in_new_rounded),
          label: Text(
            ctx.tf('Open in {method}', {'method': ctx.t(method.label)}),
          ),
        ),
      ],
      option(Icons.ios_share_rounded, 'Verify and share IPA', _Action.export),
      option(Icons.swap_horiz_rounded, 'Change update method', _Action.method),
      if (plan.handoff(update, source: true) != null)
        option(
          Icons.playlist_add_rounded,
          'Add official source',
          _Action.source,
        ),
      option(Icons.link_rounded, 'Copy IPA link', _Action.copy),
      option(Icons.open_in_new_rounded, 'Open on GitHub', _Action.release),
      option(
        Icons.settings_backup_restore_rounded,
        'Data & backup',
        _Action.backup,
      ),
    ];
  });
  if (action == null || !context.mounted) return false;
  switch (action) {
    case _Action.method:
      await _choose(ref, plan);
    case _Action.backup:
      context.go(AppRoutes.settingsData);
    case _Action.copy:
      await Clipboard.setData(ClipboardData(text: asset.downloadUrl));
      if (context.mounted) _message(context, 'Link copied');
    case _Action.release:
      if (!await openExternalUrl(update.releaseUrl) && context.mounted) {
        await Clipboard.setData(ClipboardData(text: update.releaseUrl));
        if (context.mounted) _message(context, 'Link copied');
      }
    case _Action.remote || _Action.export || _Action.source:
      final center = MediaQuery.sizeOf(context).center(Offset.zero);
      final success = await ref
          .read(updateInstallControllerProvider.notifier)
          .installIos(
            update,
            plan,
            origin: Rect.fromCenter(center: center, width: 2, height: 2),
            export: action == _Action.export,
            source: action == _Action.source,
          );
      return success && action != _Action.source;
  }
  return false;
}
