import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/platform/url_opener.dart';
import '../../../core/widgets/worker_pairing_form.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../application/legacy_addon_access.dart';
import '../application/legacy_js_addons_provider.dart';
import '../data/legacy_js_bridge.dart';
import '../domain/legacy_js_models.dart';

Future<void> showLegacyWebSetup(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _Setup());

class _Setup extends ConsumerStatefulWidget {
  const _Setup();
  @override
  ConsumerState<_Setup> createState() => _SetupState();
}

class _SetupState extends ConsumerState<_Setup> {
  Map<String, dynamic> info = legacyJsConnection();
  bool busy = false;
  bool hasError = false;
  String? message;
  bool get connected => info.isNotEmpty;

  void notify(String? text, {bool error = false}) {
    if (mounted) {
      setState(() {
        message = text;
        hasError = error;
      });
    }
  }

  Future<bool> save(
    String address,
    String key, {
    bool disconnect = false,
  }) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      if (disconnect) {
        await ref.read(legacyAddonAccessProvider.notifier).setEnabled(false);
        await legacyJsRequest('disconnect', {});
        if (!mounted) return false;
        ref.read(mirushinIdProvider)?.automatic?.changed();
        info = {};
        notify('Worker disconnected.');
      } else {
        final result = await legacyJsRequest('connect', {
          'origin': address,
          'key': key,
        });
        if (!mounted) return false;
        ref.read(mirushinIdProvider)?.automatic?.changed();
        info = result as Map<String, dynamic>;
        // Testing a connection must respect the user's explicit off switch.
        final access = await ref.read(legacyAddonAccessProvider.future);
        if (!mounted) return false;
        final enabled = access.enabled || !access.reviewed;
        await ref.read(legacyAddonAccessProvider.notifier).setEnabled(enabled);
        notify(
          enabled
              ? 'Worker verified. Legacy Web is ready.'
              : 'Worker connected. Enable Legacy Engine in Addon settings to use Legacy JS.',
        );
      }
      return true;
    } on LegacyJsAddonException catch (e) {
      notify(e.message, error: true);
    } on Object {
      notify('Could not save Legacy addon settings.', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
    return false;
  }

  Future<void> revoke(String id, String host) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await legacyJsRequest('revokeDirect', {'id': id, 'host': host});
      if (mounted) info = legacyJsConnection();
    } on LegacyJsAddonException catch (e) {
      notify(e.message, error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final grants = [
      for (final item in info['direct'] as List? ?? const [])
        if (item case {'id': final String id, 'host': final String host})
          (id: id, host: host),
    ];
    final colors = Theme.of(context).colorScheme;
    final locale = Localizations.localeOf(context).languageCode;
    final missing =
        (info['missing'] as List?)?.whereType<String>() ?? const <String>[];
    final guide = switch (locale) {
      'ru' => 'README.ru.md',
      'ja' => 'README.ja.md',
      _ => 'README.md',
    };
    return AlertDialog(
      scrollable: true,
      title: Row(
        children: [
          Icon(Icons.cloud_outlined, color: colors.primary),
          const SizedBox(width: 12),
          const Expanded(child: Text('Legacy Web')),
          IconButton(
            tooltip: context.t('Close'),
            onPressed: busy ? null : () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.t(
                'Run Legacy JS modules in this browser. Your personal Worker fetches public documents. Video plays directly from the source.',
              ),
            ),
            const SizedBox(height: 16),
            WorkerPairingForm(
              kind: WorkerKind.legacyWeb,
              address: info['origin'] as String?,
              connected: connected,
              busy: busy,
              onConnect: save,
              onDisconnect: () => save('', '', disconnect: true),
              onNotice: notify,
              guide: TextButton.icon(
                icon: const Icon(Icons.menu_book_outlined),
                label: Text(context.t('Setup guide')),
                onPressed: () => openExternalUrl(
                  'https://github.com/emp0ry/MiruShin/blob/main/legacy-web-worker/$guide',
                ),
              ),
            ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    context.t(message!),
                    style: TextStyle(
                      color: hasError ? colors.error : colors.primary,
                    ),
                  ),
                ),
              ),
            if (connected) ...[
              const SizedBox(height: 12),
              Text(
                context.t('Allowed domains'),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              SelectableText((info['hosts'] as List).join(', ')),
              if (grants.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  context.t('Direct playback permissions'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                for (final grant in grants)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      ref
                              .watch(legacyJsAddonsProvider)
                              .byId(grant.id)
                              ?.manifest
                              .sourceName ??
                          grant.id,
                    ),
                    subtitle: Text(grant.host),
                    trailing: IconButton(
                      tooltip: context.t('Revoke permission'),
                      onPressed: busy
                          ? null
                          : () => revoke(grant.id, grant.host),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
              ],
              if (missing.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  context.t('Domains requested by addons'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  context.t(
                    'Check each domain before adding it to ALLOWED_HOSTS in your Worker. Deploy the change, then test the connection.',
                  ),
                ),
                for (final host in missing)
                  Row(
                    children: [
                      Expanded(child: SelectableText(host)),
                      IconButton(
                        tooltip: context.t('Copy domain'),
                        icon: const Icon(Icons.copy_rounded),
                        onPressed: () async {
                          try {
                            await Clipboard.setData(ClipboardData(text: host));
                            notify('Domain copied.');
                          } on Object {
                            notify(
                              'Select the domain and copy it manually.',
                              error: true,
                            );
                          }
                        },
                      ),
                    ],
                  ),
              ],
            ],
            const SizedBox(height: 12),
            Text(
              context.t(
                'Use only a Worker you control. The key stays in this browser unless you choose encrypted sync in MiruShin ID.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
