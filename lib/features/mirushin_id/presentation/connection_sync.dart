import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../library/presentation/google_drive_login_flow.dart';
import '../application/automatic_connections.dart';
import '../application/connection_transfer.dart';
import '../data/mirushin_id_client.dart';
import '../data/sealed_connections.dart';

/// Auto-sync consent is separate from the regular settings sync switch.
class ConnectionSync extends ConsumerStatefulWidget {
  const ConnectionSync({
    super.key,
    required this.client,
    required this.owner,
    required this.automatic,
  });
  final MirushinIdClient client;
  final AutomaticConnections automatic;
  final String owner;
  @override
  ConsumerState<ConnectionSync> createState() => _ConnectionSyncState();
}

class _ConnectionSyncState extends ConsumerState<ConnectionSync> {
  final _key = TextEditingController();
  final _selected = <ConnectionGroup>{};
  final _messages = <String>[];
  int? _revision;
  String? _sealed;
  bool _saved = false, _visible = false, _busy = false, _login = false;
  bool get _current => mounted && widget.client.user?.id == widget.owner;
  AutomaticConnections get _auto => widget.automatic;
  bool get _new => _sealed == null;
  @override
  void dispose() {
    _key.clear();
    _key.dispose();
    super.dispose();
  }

  String _title(ConnectionGroup group) => switch (group) {
    ConnectionGroup.trackers => 'AniList · MyAnimeList · Shikimori',
    ConnectionGroup.drive => 'Google Drive',
    ConnectionGroup.watchParty => context.t('Watch with Friends'),
    ConnectionGroup.sora => 'Sora Web',
    ConnectionGroup.fanart => 'Fanart.tv',
    ConnectionGroup.tmdb => 'TMDB',
    ConnectionGroup.tvdb => 'TVDB',
  };

  Future<void> _run(Future<void> Function() action) async {
    if (!_current || _busy) return;
    setState(() {
      _busy = true;
      _messages.clear();
      _login = false;
    });
    try {
      await action();
    } on Object {
      _messages.add(
        contextIfActive(
          'Could not sync. Check the key and your connection, then reopen this section.',
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  String contextIfActive(String label) => mounted ? context.t(label) : '';

  void _load(ConnectionData response) {
    if (!_current) return;
    _revision = response['revision'] as int;
    _sealed = response['sealed'] as String?;
    _visible = false;
    _saved = false;
    _selected
      ..clear()
      ..addAll(_auto.groups);
    _key.text = _new && !_auto.enabled ? SealedConnections.generateKey() : '';
  }

  Future<void> _refresh() async {
    _load(await _auto.snapshotFor(widget.owner));
  }

  Future<bool> _confirm(String message, String action) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(c.t(action)),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(c.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(c.t(action)),
          ),
        ],
      ),
    );
    return _current && result == true;
  }

  Future<void> _configure(bool value) async {
    if (!value) {
      await _auto.disable();
      _key.clear();
      _selected.clear();
      _revision = null;
      await _refresh();
      return;
    }
    final owner = widget.owner;
    final key = _auto.enabled ? await _auto.savedKey() : _key.text.trim();
    final groups = Set.of(_selected);
    final snapshot = await _auto.snapshotFor(owner);
    if (!_current) return;
    final revision = snapshot['revision'] as int;
    final sealed = snapshot['sealed'] as String?;
    if (sealed == null && (!_new || _revision != revision)) {
      throw StateError('Copy deleted');
    }
    final data = sealed == null
        ? <ConnectionGroup, ConnectionData>{}
        : await SealedConnections.open(
            key,
            _auto.scope(owner),
            revision,
            sealed,
          );
    if (!_current) return;
    final message = [
      contextIfActive(
        'Remember the key on this device and sync the selected groups while MiruShin is open? Only enable this on a trusted device.',
      ),
      contextIfActive(
        'Existing cloud connections are restored first. Missing groups are uploaded from this device.',
      ),
      '',
      for (final g in groups) _title(g),
      if (groups.contains(ConnectionGroup.watchParty) &&
          data.containsKey(ConnectionGroup.watchParty))
        data[ConnectionGroup.watchParty]!['relayUrl'] as String,
      if (groups.contains(ConnectionGroup.sora) &&
          data.containsKey(ConnectionGroup.sora))
        data[ConnectionGroup.sora]!['origin'] as String,
      if (groups.contains(ConnectionGroup.drive)) ...[
        data[ConnectionGroup.drive]?['email'] as String? ?? '',
        contextIfActive('Connecting Drive can start library sync.'),
      ],
    ].join('\n');
    if (!await _confirm(message, 'Enable automatic sync')) return;
    await _auto.enable(key, groups, revision);
    if (!_current) return;
    _key.clear();
    _visible = false;
    await _refresh();
  }

  Future<void> _erase() async {
    if (!await _confirm(
      context.t(
        _auto.partyOnly
            ? 'Remove the Watch with Friends connection from MiruShin ID?'
            : 'Remove these encrypted connections from MiruShin ID? Devices stay signed in.',
      ),
      'Delete cloud copy',
    )) {
      return;
    }
    final result = await _auto.snapshotFor(
      widget.owner,
      expected: _revision,
      erase: true,
    );
    if (!_current) return;
    await _auto.disable();
    if (!_current) return;
    _load(result);
    _messages.add(contextIfActive('Cloud copy deleted.'));
  }

  Future<void> _sync(bool upload) async {
    final owner = widget.owner;
    final key = _auto.enabled ? await _auto.savedKey() : _key.text.trim();
    if (_auto.enabled) {
      final latest = await _auto.snapshotFor(owner);
      if (!_current || !_auto.enabled) return;
      _sealed = latest['sealed'] as String?;
      _revision = latest['revision'] as int;
      if (_sealed == null) throw StateError('Copy deleted');
    }
    if (!_current) return;
    final revision = _revision!;
    final transfer = ref.read(connectionTransferProvider);
    final data = _new
        ? <ConnectionGroup, ConnectionData>{}
        : await SealedConnections.open(
            key,
            _auto.scope(owner),
            revision,
            _sealed!,
          );
    if (!_current) return;
    final items = <ConnectionGroup>[];
    for (final group in _selected) {
      if (upload) {
        final local = await transfer.capture(group);
        if (!_current) return;
        if (local == null) {
          _messages.add(
            '${_title(group)} · ${contextIfActive("No saved connection")}',
          );
          continue;
        }
        data[group] = local;
      } else if (!data.containsKey(group)) {
        _messages.add(
          '${_title(group)} · ${contextIfActive("No saved connection")}',
        );
        continue;
      }
      items.add(group);
    }
    if (items.isEmpty || !_current) return;
    final summary = [
      contextIfActive(
        upload
            ? 'Update these groups in the encrypted cloud copy? Other groups stay unchanged.'
            : 'Apply these connections to this device? Matching credentials may be replaced.',
      ),
      '',
      for (final g in items) _title(g),
      if (!upload && items.contains(ConnectionGroup.watchParty))
        data[ConnectionGroup.watchParty]!['relayUrl'] as String,
      if (!upload && items.contains(ConnectionGroup.sora))
        data[ConnectionGroup.sora]!['origin'] as String,
      if (!upload && items.contains(ConnectionGroup.drive)) ...[
        data[ConnectionGroup.drive]!['email'] as String? ?? '',
        contextIfActive('Connecting Drive can start library sync.'),
      ],
    ].join('\n');
    if (!await _confirm(
      summary,
      upload ? 'Save encrypted copy' : 'Restore selected',
    )) {
      return;
    }
    if (upload) {
      final envelope = await SealedConnections.seal(
        key,
        _auto.scope(owner),
        revision + 1,
        data,
      );
      if (!_current) return;
      final result = await _auto.snapshotFor(
        owner,
        expected: revision,
        sealed: envelope,
      );
      if (!_current) return;
      _revision = result['revision'] as int;
      _sealed = result['sealed'] as String;
      _visible = false;
      _messages.add(contextIfActive('Encrypted copy saved.'));
    } else {
      // Reject stale reads as well as stale writes.
      final latest = await _auto.snapshotFor(owner);
      if (latest['revision'] != revision || latest['sealed'] != _sealed) {
        throw StateError('Stale');
      }
      for (final g in items) {
        if (!_current) return;
        String status;
        try {
          await transfer.restore(g, data[g]!, () => _current);
          status = 'Restored';
        } on DriveLoginRequired {
          status = 'Sign in again to renew access.';
          _login = true;
        } on Object {
          status = 'Could not restore. Check the account or reconnect.';
        }
        _messages.add('${_title(g)} · ${contextIfActive(status)}');
      }
    }
    _selected
      ..clear()
      ..addAll(_auto.groups);
    _key.clear();
    if (_auto.enabled) await _auto.sync();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _auto,
    builder: (context, _) => _buildSection(context),
  );

  Widget _buildSection(BuildContext context) {
    final automatic = _auto.enabled;
    final busy = _busy || _auto.running;
    final enabled =
        !busy &&
        _revision != null &&
        _selected.isNotEmpty &&
        (automatic || (_new ? _saved : _key.text.trim().isNotEmpty));
    final toggle = CompactSwitchTile(
      contentPadding: EdgeInsets.zero,
      title: Text(context.t('Sync connections automatically')),
      subtitle: Text(
        context.t(
          automatic
              ? 'Turning this off or signing out removes the saved key from this device.'
              : 'Choose groups above. This device will remember the key.',
        ),
      ),
      value: automatic,
      onChanged: automatic
          ? (_busy ? null : (_) => _run(() => _configure(false)))
          : enabled
          ? (_) => _run(() => _configure(true))
          : null,
    );
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: const Icon(Icons.enhanced_encryption_outlined),
      title: Text(
        context.t(
          _auto.partyOnly ? 'Watch with Friends' : 'Encrypted connections',
        ),
      ),
      subtitle: Text(
        context.t(
          automatic
              ? 'Automatic sync is on for this device'
              : 'Manual sync with a separate key',
        ),
      ),
      onExpansionChanged: (open) {
        if (_busy) return;
        if (open) {
          _run(_refresh);
        } else {
          _key.clear();
          _selected.clear();
          _revision = null;
          _sealed = null;
          _messages.clear();
          _visible = false;
          _login = false;
        }
      },
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.t(
                'Only the groups you choose are sent. Anyone with your key and access to your account can restore them. MiruShin cannot recover a lost key.',
              ),
            ),
            if (automatic) toggle,
            if (_auto.needsKey)
              Text(
                context.t(
                  'The cloud key changed. Reopen this section to enter the new key.',
                ),
              ),
            if (_auto.failed)
              Text(
                context.t(
                  'Automatic sync could not finish. Check your connection.',
                ),
              ),
            for (final entry in _auto.issues.entries)
              Text(
                [
                  _title(entry.key),
                  context.t(switch (entry.value) {
                    ConnectionIssue.conflict =>
                      'Both copies changed. Choose Save or Restore below.',
                    ConnectionIssue.disconnected =>
                      'Disconnected locally. Reconnect or restore to resume.',
                    ConnectionIssue.driveLogin =>
                      'Sign in again to renew access.',
                    ConnectionIssue.unavailable =>
                      'Could not restore. Check the account or reconnect.',
                  }),
                ].join(' · '),
              ),
            if (_revision != null) ...[
              if (!automatic) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _key,
                  readOnly: _new,
                  obscureText: !_visible,
                  enableSuggestions: false,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  enabled: !_busy,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: context.t(
                      _new ? 'New recovery key' : 'Recovery key',
                    ),
                    suffixIcon: IconButton(
                      tooltip: context.t('Show or hide key'),
                      icon: Icon(
                        _visible
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () => setState(() {
                        _visible = !_visible;
                      }),
                    ),
                  ),
                ),
                if (_new) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              await Clipboard.setData(
                                ClipboardData(text: _key.text),
                              );
                              _messages.add(
                                contextIfActive(
                                  'Key copied. Save it in your password manager.',
                                ),
                              );
                            }),
                      icon: const Icon(Icons.copy_rounded),
                      label: Text(context.t('Copy key')),
                    ),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _saved,
                    onChanged: _busy
                        ? null
                        : (v) => setState(() {
                            _saved = v == true;
                          }),
                    title: Text(context.t('I saved the key outside MiruShin.')),
                  ),
                ],
              ],
              const Divider(),
              for (final g in ConnectionGroup.values)
                if (_auto.accepts(g))
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selected.contains(g),
                    title: Text(_title(g)),
                    subtitle: switch (g) {
                      ConnectionGroup.trackers => Text(
                        context.t(
                          'All saved tracker accounts, tokens and custom OAuth settings',
                        ),
                      ),
                      ConnectionGroup.drive => Text(
                        context.t(
                          'Drive login only. Google may ask you to sign in again.',
                        ),
                      ),
                      ConnectionGroup.watchParty || ConnectionGroup.sora =>
                        Text(context.t('Worker address and pairing key only')),
                      ConnectionGroup.tvdb => Text(
                        context.t('Personal API key and subscriber PIN'),
                      ),
                      _ => Text(context.t('Personal API key')),
                    },
                    onChanged: _busy
                        ? null
                        : (v) => setState(() {
                            if (v == true) {
                              _selected.add(g);
                            } else {
                              _selected.remove(g);
                            }
                          }),
                  ),
              if (!automatic) toggle,
              if (automatic && !setEquals(_selected, _auto.groups))
                FilledButton.tonal(
                  onPressed: enabled
                      ? () => _run(() => _configure(true))
                      : null,
                  child: Text(context.t('Update automatic sync groups')),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: enabled ? () => _run(() => _sync(true)) : null,
                    child: Text(context.t('Save encrypted copy')),
                  ),
                  if (!_new)
                    OutlinedButton(
                      onPressed: enabled
                          ? () => _run(() => _sync(false))
                          : null,
                      child: Text(context.t('Restore selected')),
                    ),
                  if (!_new)
                    TextButton(
                      onPressed: busy ? null : () => _run(_erase),
                      child: Text(context.t('Delete cloud copy')),
                    ),
                ],
              ),
            ],
            if (busy) const LinearProgressIndicator(),
            for (final msg in _messages)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Semantics(liveRegion: true, child: Text(msg)),
              ),
            if (_login ||
                _auto.issues.containsValue(ConnectionIssue.driveLogin))
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _run(() => loginGoogleDrive(context, ref)),
                child: Text(context.t('Connect Google Drive')),
              ),
          ],
        ),
      ],
    );
  }
}
