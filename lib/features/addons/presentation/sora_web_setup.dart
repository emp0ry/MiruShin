import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/platform/url_opener.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../application/legacy_addon_access.dart';
import '../application/sora_addons_provider.dart';
import '../data/sora_bridge.dart';
import '../domain/sora_models.dart';

const soraWorkerRepository =
    'https://github.com/emp0ry/MiruShin/tree/main/sora-web-worker';
const soraWorkerDeploy =
    'https://deploy.workers.cloudflare.com/?url=$soraWorkerRepository';

Future<void> showSoraWebSetup(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _Setup());

class _Setup extends ConsumerStatefulWidget {
  const _Setup();
  @override
  ConsumerState<_Setup> createState() => _SetupState();
}

class _SetupState extends ConsumerState<_Setup> {
  Map<String, dynamic> info = soraConnection();
  late final address = TextEditingController(text: info['origin'] as String?);
  final pairing = TextEditingController();
  bool busy = false;
  bool reveal = false;
  bool hasError = false;
  String? message;
  bool get connected => info.isNotEmpty;

  @override
  void dispose() {
    address.dispose();
    pairing.dispose();
    super.dispose();
  }

  void notify(String text, {bool error = false}) {
    if (mounted) {
      setState(() {
        message = text;
        hasError = error;
      });
    }
  }

  Future<void> copyKey() async {
    try {
      await Clipboard.setData(ClipboardData(text: pairing.text.trim()));
      notify('Key copied. Paste it into PAIRING_KEY in Cloudflare.');
    } on Object {
      notify('Copy the pairing key manually.', error: true);
    }
  }

  Future<void> deploy() async {
    if (pairing.text.trim().isEmpty) {
      final rng = Random.secure();
      pairing.text = List.generate(
        32,
        (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(pairing.text.trim())) {
      notify('Check the pairing key and the Worker secret.', error: true);
      return;
    }
    // Open the setup page in the same user gesture. Never put a key in a URL.
    final copied = copyKey();
    final opened = await openExternalUrl(soraWorkerDeploy);
    await copied;
    if (!opened) {
      notify('Could not open Cloudflare. Use the setup guide.', error: true);
    }
  }

  Future<void> save({bool disconnect = false}) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      if (disconnect) {
        await ref.read(legacyAddonAccessProvider.notifier).setEnabled(false);
        await soraRequest('disconnect', {});
        if (!mounted) return;
        ref.read(mirushinIdProvider)?.automatic?.changed();
        info = {};
        address.clear();
        pairing.clear();
        notify('Worker disconnected.');
      } else {
        final result = await soraRequest('connect', {
          'origin': address.text.trim(),
          'key': pairing.text.trim(),
        });
        if (!mounted) return;
        ref.read(mirushinIdProvider)?.automatic?.changed();
        info = result as Map<String, dynamic>;
        pairing.clear();
        reveal = false;
        // Testing a connection must respect the user's explicit off switch.
        final access = await ref.read(legacyAddonAccessProvider.future);
        if (!mounted) return;
        final enabled = access.enabled || !access.reviewed;
        await ref.read(legacyAddonAccessProvider.notifier).setEnabled(enabled);
        notify(
          enabled
              ? 'Worker verified. Sora Web is ready.'
              : 'Worker connected. Enable Legacy Engine in Addon settings to use Sora.',
        );
      }
    } on SoraAddonException catch (e) {
      notify(e.message, error: true);
    } on Object {
      notify('Could not save Legacy addon settings.', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> revoke(String id, String host) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await soraRequest('revokeDirect', {'id': id, 'host': host});
      if (mounted) info = soraConnection();
    } on SoraAddonException catch (e) {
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
          const Expanded(child: Text('Sora Web')),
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
                'Run Sora modules in this browser. Your personal Worker fetches public documents. Video plays directly from the source.',
              ),
            ),
            const SizedBox(height: 16),
            if (!connected) ...[
              Text(
                context.t('1. Deploy your Worker'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                context.t(
                  'Deploy copies a new key. Paste it into PAIRING_KEY and set ALLOWED_HOSTS to the exact domains your addons need.',
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: busy ? null : deploy,
                icon: const Icon(Icons.open_in_new_rounded),
                label: Text(context.t('Deploy to Cloudflare')),
              ),
              const SizedBox(height: 16),
              Text(
                context.t('2. Connect this browser'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pairing,
                enabled: !busy,
                autocorrect: false,
                enableSuggestions: false,
                obscureText: !reveal,
                decoration: InputDecoration(
                  labelText: context.t('Pairing key'),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: context.t('Show or hide key'),
                        onPressed: () => setState(() => reveal = !reveal),
                        icon: Icon(
                          reveal
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                      ),
                      IconButton(
                        tooltip: context.t('Copy key'),
                        onPressed: () =>
                            pairing.text.isNotEmpty ? copyKey() : null,
                        icon: const Icon(Icons.copy_rounded),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: address,
              enabled: !busy && !connected,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: context.t('Worker address'),
                hintText: 'https://mirushin-sora.your-name.workers.dev',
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
                              .watch(soraAddonsProvider)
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
            const SizedBox(height: 12),
            if (busy)
              const LinearProgressIndicator()
            else
              FilledButton.icon(
                onPressed: save,
                icon: const Icon(Icons.verified_outlined),
                label: Text(
                  context.t(connected ? 'Test connection' : 'Test and connect'),
                ),
              ),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.menu_book_outlined),
                  label: Text(context.t('Setup guide')),
                  onPressed: () => openExternalUrl(
                    'https://github.com/emp0ry/MiruShin/blob/main/sora-web-worker/$guide',
                  ),
                ),
                if (connected)
                  TextButton(
                    onPressed: busy ? null : () => save(disconnect: true),
                    child: Text(context.t('Disconnect')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
