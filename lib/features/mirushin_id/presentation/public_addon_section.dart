import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../addons/application/universal_addons.dart';
import '../../addons/data/addon_transport.dart';
import '../../addons/protocol/addon_urls.dart';
import '../application/mirushin_id_controller.dart';
import '../application/public_addon.dart';

class PublicAddonSection extends ConsumerStatefulWidget {
  const PublicAddonSection({required this.model, super.key});
  final MirushinIdController model;

  @override
  ConsumerState<PublicAddonSection> createState() => _PublicAddonSectionState();
}

class _PublicAddonSectionState extends ConsumerState<PublicAddonSection> {
  AddonCancellation? _request;
  bool _busy = false;
  bool _error = false;

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(dialog.t(title)),
          content: SingleChildScrollView(child: Text(message)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(dialog.t('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(dialog.t(action)),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _handle(
    PublicAddon item, {
    bool restore = false,
    bool remove = false,
  }) async {
    final model = widget.model;
    final owner = model.user?.id;
    if (_busy || owner == null || !model.canShareAddons) return;
    bool valid() =>
        mounted &&
        identical(widget.model, model) &&
        model.user?.id == owner &&
        model.canShareAddons &&
        (!restore ||
            model.publicAddons.any(
              (e) => e.key == item.key && e.value == item.value,
            ));
    setState(() {
      _busy = true;
      _error = false;
    });
    try {
      if (!restore) {
        final prompt = remove
            ? 'Remove this reference from MiruShin ID? Installed addons stay on this device.'
            : 'Only save public addresses. MiruShin ID stores the full URL, identity digest, protocol, priority and enabled state. Never save an address tied to your account.';
        final approved =
            !remove &&
            model.publicAddons.any(
              (e) => e.key == item.key && e.url == item.url,
            );
        if ((!approved &&
                !await _confirm(
                  item.url,
                  context.t(prompt),
                  remove ? 'Remove' : 'Save reference',
                )) ||
            !valid()) {
          return;
        }
        if (!remove) {
          final registry = ref.read(universalAddonsProvider).value;
          final current = registry != null && item.rank < registry.length
              ? registry[item.rank].publicCandidate(
                  item.rank,
                  paths: model.extendedPortable,
                )
              : null;
          if (current?.key != item.key || current?.value != item.value) return;
        }
        await model.savePublicAddon(item, owner, remove: remove);
        return;
      }
      if (!await _confirm(
            'Preview addon',
            '${item.url}\n\n${context.t('Preview contacts this domain. Check that you trust it before continuing.')}',
            'Preview',
          ) ||
          !valid()) {
        return;
      }
      final controller = ref.read(universalAddonsProvider.notifier);
      final request = AddonCancellation();
      setState(() => _request = request);
      final addon = await controller
          .inspect(item.url, allowLocal: false, cancellation: request)
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () {
              request.cancel();
              throw StateError('Timeout');
            },
          );
      if (!valid() || !mounted || request.isCancelled) return;
      setState(() => _request = null);
      if (!addon.matchesPublic(item)) throw StateError('Identity changed');
      final status = context.t(item.enabled ? 'Enabled' : 'Disabled');
      if (!await _confirm(
            'Install addon',
            '${item.host}\n${addon.manifest.name} · ${addon.manifest.version}\n${item.protocol} · $status\n${context.t('Priority')} ${item.rank + 1}',
            'Install',
          ) ||
          !valid()) {
        return;
      }
      await controller.restorePublic(addon, item, valid);
    } on Object {
      if (mounted && _request?.isCancelled != true) {
        setState(() => _error = true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _request = null;
          _busy = false;
        });
      }
    }
  }

  Future<void> _match() async {
    final model = widget.model;
    final owner = model.user?.id;
    if (_busy || owner == null || model.unmatchedHints.isEmpty) return;
    bool valid() =>
        mounted &&
        identical(widget.model, model) &&
        model.user?.id == owner &&
        model.canShareAddons;
    setState(() {
      _busy = true;
      _error = false;
    });
    try {
      var input = '';
      final address = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(d.t('Match a local address')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  d.t(
                    'Preview contacts the site. The address stays on this device. A matching ID does not verify the publisher.',
                  ),
                ),
                TextField(
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    hintText: 'https://…/manifest.json',
                  ),
                  onChanged: (v) => input = v.trim(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: Text(d.t('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, input),
              child: Text(d.t('Preview')),
            ),
          ],
        ),
      );
      if (address == null || !valid()) return;
      if (!canMatchAddonAddress(address)) throw const FormatException();
      final controller = ref.read(universalAddonsProvider.notifier);
      final request = AddonCancellation();
      setState(() => _request = request);
      final addon = await controller
          .inspect(address, allowLocal: false, cancellation: request)
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () {
              if (mounted) setState(() => _request = null);
              request.cancel();
              throw StateError('Timeout');
            },
          );
      if (!valid() || !mounted || request.isCancelled) return;
      setState(() => _request = null);
      final hint = model.unmatchedHints.singleWhere(addon.matchesHint);
      bool approved() => valid() && model.unmatchedHints.contains(hint);
      final status = context.t(hint.enabled ? 'Enabled' : 'Disabled');
      if (!await _confirm(
            'Install addon',
            '${addon.url.host}\n${addon.manifest.name} · ${addon.manifest.version}\n$status · ${context.t('Priority')} ${hint.rank + 1}\n\n${context.t('Install only if you trust this site.')}',
            'Install',
          ) ||
          !approved()) {
        return;
      }
      await controller.restoreMatched(addon, hint, approved);
    } on Object {
      if (mounted && _request?.isCancelled != true) {
        setState(() => _error = true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _request = null;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!addonTransportAvailable) return const SizedBox.shrink();
    final registry = ref.watch(universalAddonsProvider);
    final local = registry.value ?? const <NetworkAddon>[];
    final saved = widget.model.publicAddons;
    final candidates = [
      for (final (index, addon) in local.indexed)
        if (addon.publicCandidate(index, paths: widget.model.extendedPortable)
            case final item?)
          if (!saved.any((e) => e.key == item.key && e.value == item.value))
            item,
    ];
    final missing = widget.model.unmatchedHints.isNotEmpty;
    if (!missing && saved.isEmpty && candidates.isEmpty) {
      return const SizedBox.shrink();
    }
    return ExpansionTile(
      title: Text(context.t('Public addon references')),
      tilePadding: EdgeInsets.zero,
      children: [
        Text(
          context.t(
            'Save up to 24 public manifest URLs. Review each addon before installing it. Configured links stay local.',
          ),
        ),
        if (missing)
          OutlinedButton.icon(
            onPressed: _busy ? null : _match,
            icon: const Icon(Icons.link_rounded),
            label: Text(context.t('Match a local address')),
          ),
        if (_error)
          Text(
            context.t(
              'Could not update or restore this reference. Check the addon and try again.',
            ),
          ),
        if (_request != null)
          TextButton(
            onPressed: _request!.cancel,
            child: Text(context.t('Cancel')),
          ),
        for (final item in saved)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(item.url),
            subtitle: Text(
              '${item.protocol} · ${context.t(item.enabled ? 'Enabled' : 'Disabled')} · ${item.rank + 1}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (registry.hasValue &&
                    !local.any(
                      (a) =>
                          a.url.toString() == item.url ||
                          a.key.startsWith(item.key.substring(4)),
                    ))
                  IconButton(
                    tooltip: context.t('Preview addon'),
                    onPressed: _busy
                        ? null
                        : () => _handle(item, restore: true),
                    icon: const Icon(Icons.download_outlined),
                  ),
                IconButton(
                  tooltip: context.t('Remove cloud reference'),
                  onPressed: _busy ? null : () => _handle(item, remove: true),
                  icon: const Icon(Icons.cloud_off_outlined),
                ),
              ],
            ),
          ),
        for (final item in candidates)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(item.url),
            subtitle: Text(
              '${item.protocol} · ${context.t(item.enabled ? 'Enabled' : 'Disabled')} · ${item.rank + 1}',
            ),
            trailing: IconButton(
              tooltip: context.t('Save reference'),
              onPressed:
                  _busy ||
                      (saved.length >= PublicAddon.limit &&
                          !saved.any((e) => e.key == item.key))
                  ? null
                  : () => _handle(item),
              icon: const Icon(Icons.cloud_upload_outlined),
            ),
          ),
      ],
    );
  }
}
