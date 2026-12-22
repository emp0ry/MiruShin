import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/localization/app_localizations.dart';
import '../platform/url_opener.dart';
import '../security/worker_pairing_file.dart';

export '../security/worker_pairing_file.dart' show WorkerKind;

/// A saved key never enters a text controller. An empty key is passed only
/// when testing the saved address, never when replacing a connection.
class WorkerPairingForm extends StatefulWidget {
  const WorkerPairingForm({
    super.key,
    required this.kind,
    required this.address,
    required this.connected,
    required this.busy,
    required this.onConnect,
    required this.onDisconnect,
    required this.onNotice,
    required this.guide,
  });

  final WorkerKind kind;
  final bool connected, busy;
  final String? address;
  final Future<bool> Function(String address, String key) onConnect;
  final VoidCallback onDisconnect;
  final void Function(String? text, {bool error}) onNotice;
  final Widget guide;

  @override
  State<WorkerPairingForm> createState() => _WorkerPairingFormState();
}

class _WorkerPairingFormState extends State<WorkerPairingForm> {
  late final _address = TextEditingController(text: widget.address);
  final _pairing = TextEditingController();
  bool _reveal = false, _editing = false, _picking = false;
  bool get _saved => widget.connected && !_editing;
  bool get _busy => widget.busy || _picking;

  void _reset() {
    _address.text = widget.address ?? '';
    _pairing.clear();
    _editing = _reveal = false;
  }

  @override
  void didUpdateWidget(WorkerPairingForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.address != oldWidget.address ||
        widget.connected != oldWidget.connected) {
      _reset();
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _pairing.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    setState(() => _picking = true);
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'TXT',
            extensions: ['txt'],
            mimeTypes: ['text/plain'],
            uniformTypeIdentifiers: ['public.plain-text'],
          ),
        ],
      );
      if (file == null || !mounted || _saved) return;
      final pair = await WorkerPairingFile.read(file, kind: widget.kind);
      if (!mounted || _saved) return;
      _reveal = false;
      _address.text = pair.address;
      _pairing.text = pair.key;
      widget.onNotice('Check the Worker address, then test and connect.');
    } on Object {
      if (mounted) {
        widget.onNotice('Could not read this pairing file.', error: true);
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _copy() async {
    if (_pairing.text.trim().isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: _pairing.text.trim()));
      if (mounted) {
        widget.onNotice('Key copied. Paste it into PAIRING_KEY in Cloudflare.');
      }
    } on Object {
      if (mounted) {
        widget.onNotice('Copy the pairing key manually.', error: true);
      }
    }
  }

  Future<void> _deploy() async {
    if (_pairing.text.trim().isEmpty) {
      final rng = Random.secure();
      _pairing.text = List.generate(
        32,
        (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(_pairing.text.trim())) {
      widget.onNotice(
        'Check the pairing key and the Worker secret.',
        error: true,
      );
      return;
    }
    // Keep the browser gesture. The key never goes in the deploy URL.
    final copied = _copy();
    final folder = widget.kind.folder;
    final opened = await openExternalUrl(
      'https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/$folder',
    );
    await copied;
    if (mounted && !opened) {
      widget.onNotice(
        'Could not open Cloudflare. Use the setup guide.',
        error: true,
      );
    }
  }

  Future<void> _connect() async {
    final key = _saved ? '' : _pairing.text.trim();
    if (!_saved && key.isEmpty) {
      widget.onNotice(
        'Enter the 64-character pairing key from your Worker.',
        error: true,
      );
      return;
    }
    final ok = await widget.onConnect(
      _saved ? widget.address! : _address.text.trim(),
      key,
    );
    if (mounted && ok) {
      setState(() {
        _pairing.clear();
        _editing = _reveal = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_saved) ...[
          Text(
            context.t('Worker address'),
            style: Theme.of(context).textTheme.labelLarge,
          ),
          SelectableText(widget.address!),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(
                Icons.verified_user_outlined,
                size: 20,
                color: colors.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(context.t('Pairing key saved on this device.')),
              ),
            ],
          ),
        ] else ...[
          OutlinedButton.icon(
            onPressed: _busy ? null : _import,
            icon: const Icon(Icons.file_open_outlined),
            label: Text(context.t('Import pairing file')),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const PageStorageKey('worker-address'),
            controller: _address,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: context.t('Worker address'),
              hintText: 'https://example.workers.dev',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const PageStorageKey('worker-pairing-key'),
            controller: _pairing,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            obscureText: !_reveal,
            decoration: InputDecoration(
              labelText: context.t('Pairing key'),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: context.t('Show or hide key'),
                    onPressed: _busy
                        ? null
                        : () => setState(() => _reveal = !_reveal),
                    icon: Icon(
                      _reveal
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                  ),
                  IconButton(
                    tooltip: context.t('Copy key'),
                    onPressed: _busy ? null : _copy,
                    icon: const Icon(Icons.copy_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_busy)
          const LinearProgressIndicator()
        else
          FilledButton.icon(
            onPressed: _connect,
            icon: const Icon(Icons.verified_outlined),
            label: Text(
              context.t(_saved ? 'Test connection' : 'Test and connect'),
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          children: [
            if (widget.connected)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        widget.onNotice(null);
                        setState(() {
                          if (_editing) {
                            _reset();
                          } else {
                            _editing = true;
                          }
                        });
                      },
                child: Text(
                  context.t(_editing ? 'Cancel' : 'Change connection'),
                ),
              ),
            if (_saved)
              TextButton(
                onPressed: _busy ? null : widget.onDisconnect,
                child: Text(context.t('Disconnect')),
              ),
            widget.guide,
          ],
        ),
        if (!_saved)
          ExpansionTile(
            key: PageStorageKey('deploy-${widget.kind.name}'),
            tilePadding: EdgeInsets.zero,
            title: Text(context.t('Set up a new Worker')),
            children: [
              Text(
                context.t(switch (widget.kind) {
                  WorkerKind.legacyWeb =>
                    'Deploy copies a new key. Paste it into PAIRING_KEY and set ALLOWED_HOSTS to the exact domains your addons need.',
                  WorkerKind.party =>
                    'Paste the copied key into PAIRING_KEY in Cloudflare. Use a separate key for Legacy Web.',
                  WorkerKind.push =>
                    'Paste the copied key into PAIRING_KEY in Cloudflare. Your Worker creates the push keys automatically.',
                }),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _deploy,
                icon: const Icon(Icons.open_in_new_rounded),
                label: Text(context.t('Deploy to Cloudflare')),
              ),
            ],
          ),
      ],
    );
  }
}
