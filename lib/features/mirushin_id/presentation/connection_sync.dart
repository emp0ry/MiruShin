import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../library/presentation/google_drive_login_flow.dart';
import '../application/automatic_connections.dart';
import '../application/connection_copy.dart';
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
    this.partyAutomatic,
    this.pushAutomatic,
  });
  final MirushinIdClient client;
  final AutomaticConnections automatic;
  final AutomaticConnections? partyAutomatic, pushAutomatic;
  final String owner;
  @override
  ConsumerState<ConnectionSync> createState() => _ConnectionSyncState();
}

class _ConnectionSyncState extends ConsumerState<ConnectionSync> {
  final _key = TextEditingController();
  final _selected = <ConnectionGroup>{};
  final _messages = <String>[];
  final _otherKeys = <AutomaticConnections, TextEditingController>{};
  final _copies = <AutomaticConnections, ConnectionCopy>{};
  bool _expanded = false;
  late final _binding = widget.client.connectionBinding;
  bool _saved = false, _visible = false, _busy = false, _login = false;
  bool get _current =>
      mounted &&
      widget.client.user?.id == widget.owner &&
      widget.client.connectionBinding == _binding;

  List<AutomaticConnections> get _sources => [
    widget.automatic,
    ?widget.partyAutomatic,
    if (kIsWeb) ?widget.pushAutomatic,
  ];
  bool get _automatic => _sources.any((a) => a.enabled);
  Set<ConnectionGroup> get _active => {
    for (final a in _sources)
      if (a.enabled) ...a.groups,
  };
  bool get _new => !_copies.values.any((c) => c.exists);

  // Old copies can have different recovery keys. Use the primary field
  // for the first selected copy unless this device remembers a key.
  Iterable<AutomaticConnections> get _alternates {
    final existing = _copies.values
        .where(
          (copy) =>
              copy.exists &&
              !copy.sync.enabled &&
              _selected.any(copy.sync.accepts),
        )
        .map((copy) => copy.sync);
    return _automatic ? existing : existing.skip(1);
  }

  void _clearOtherKeys({bool unusedOnly = false}) {
    for (final entry in _otherKeys.entries) {
      if (!unusedOnly || !_alternates.contains(entry.key)) entry.value.clear();
    }
  }

  @override
  void dispose() {
    for (final controller in _otherKeys.values) {
      controller.clear();
      controller.dispose();
    }
    _key.clear();
    _key.dispose();
    super.dispose();
  }

  String _title(ConnectionGroup group) => switch (group) {
    ConnectionGroup.trackers => 'AniList · MyAnimeList · Shikimori',
    ConnectionGroup.drive => 'Google Drive',
    ConnectionGroup.watchParty => context.t('Watch with Friends'),
    ConnectionGroup.legacyWeb => 'Legacy Web',
    ConnectionGroup.webPush => 'Web Push',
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
          if (!_expanded) _clear();
          _busy = false;
        });
      }
    }
  }

  String contextIfActive(String label) => mounted ? context.t(label) : '';

  void _clear() {
    _key.clear();
    _clearOtherKeys();
    _copies.clear();
    _selected.clear();
    _visible = _saved = false;
  }

  Future<void> _refresh() async {
    _clear();
    for (final source in _sources) {
      try {
        final copy = await ConnectionCopy.read(source, widget.owner);
        if (!_current || !_expanded) return;
        _copies[source] = copy;
      } on Object {
        if (!_current || !_expanded) return;
        // An unreachable copy must never be treated as an empty one.
        _messages.add(
          [
            _name(source),
            contextIfActive('Could not load this cloud copy.'),
          ].join(' · '),
        );
      }
    }
    _selected.addAll(
      _active.where((g) => _copies.keys.any((a) => a.accepts(g))),
    );
    if (_copies.isNotEmpty && _new && !_automatic) {
      _key.text = SealedConnections.generateKey();
    }
  }

  String _name(AutomaticConnections source) =>
      contextIfActive(switch (source.kind) {
        ConnectionScope.main => 'Other connections',
        ConnectionScope.party => 'Watch with Friends',
        ConnectionScope.webPush => 'Web Push',
      });

  Future<List<OpenConnectionCopy>> _prepare() async {
    final result = <OpenConnectionCopy>[];
    final remembered = _sources.where((a) => a.enabled).firstOrNull;
    final alternates = _alternates.toSet();
    final selected = Set.of(_selected);
    for (final entry in _copies.entries) {
      final source = entry.key;
      final groups = selected.where(source.accepts).toSet();
      if (groups.isEmpty) continue;
      if (!_current) throw StateError('Account changed');
      final otherKey = _otherKeys[source]?.text.trim() ?? '';
      final key = source.enabled
          ? await source.savedKey()
          : alternates.contains(source) && otherKey.isNotEmpty
          ? otherKey
          : remembered != null
          ? await remembered.savedKey()
          : _key.text.trim();
      final copy = source.enabled
          ? await ConnectionCopy.read(source, widget.owner)
          : entry.value;
      if (!copy.exists &&
          (entry.value.exists || entry.value.revision != copy.revision)) {
        throw StateError('Copy deleted');
      }
      final data = await copy.open(key);
      result.add(OpenConnectionCopy(copy, groups, key, data));
    }
    if (result.isEmpty) throw StateError('No selection');
    return result;
  }

  List<String> _summary(
    List<OpenConnectionCopy> copies, {
    bool restore = true,
  }) => [
    for (final item in copies)
      for (final g in item.groups) ...[
        _title(g),
        if (restore && item.data.containsKey(g)) ...[
          if (g == ConnectionGroup.watchParty)
            item.data[g]!['relayUrl'] as String,
          if (g == ConnectionGroup.legacyWeb || g == ConnectionGroup.webPush)
            item.data[g]!['origin'] as String,
          if (g == ConnectionGroup.drive)
            item.data[g]!['email'] as String? ?? '',
        ],
        if (restore && g == ConnectionGroup.drive)
          contextIfActive('Connecting Drive can start library sync.'),
      ],
  ];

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
      await Future.wait([for (final source in _sources) source.disable()]);
      if (_current) await _refresh();
      return;
    }
    final items = await _prepare();
    if (!_current) return;
    final removed = _active.difference(_selected);
    final message = [
      contextIfActive(
        'Remember the key on this device and sync the selected groups while MiruShin is open? Only enable this on a trusted device.',
      ),
      contextIfActive(
        'Existing cloud connections are restored first. Missing groups are uploaded from this device.',
      ),
      '',
      ..._summary(items),
      if (removed.isNotEmpty) ...[
        '',
        contextIfActive('Stop automatic sync for these groups'),
        for (final g in removed) _title(g),
      ],
    ].join('\n');
    if (!await _confirm(message, 'Enable automatic sync')) return;
    await Future.wait(items.map((item) => item.copy.checkCurrent()));
    for (final item in items) {
      if (!_current) return;
      final source = item.copy.sync;
      if (!setEquals(source.groups, item.groups)) {
        await source.enable(item.key, item.groups, item.copy.revision);
      }
    }
    for (final source in _copies.keys) {
      if (!_current) return;
      if (source.enabled && !_selected.any(source.accepts)) {
        await source.disable();
      }
    }
    if (_current) await _refresh();
  }

  Future<void> _erase(List<ConnectionCopy> copies) async {
    final copy = copies.length == 1
        ? copies.single
        : await showDialog<ConnectionCopy>(
            context: context,
            builder: (c) => SimpleDialog(
              title: Text(c.t('Delete cloud copy')),
              children: [
                for (final item in copies)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, item),
                    child: Text(_name(item.sync)),
                  ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(c),
                  child: Text(c.t('Cancel')),
                ),
              ],
            ),
          );
    if (!_current || copy == null) return;
    final source = copy.sync;
    if (!await _confirm(
      contextIfActive(switch (source.kind) {
        ConnectionScope.main =>
          'Remove these encrypted connections from MiruShin ID? Devices stay signed in.',
        ConnectionScope.party =>
          'Remove the Watch with Friends connection from MiruShin ID?',
        ConnectionScope.webPush =>
          'Remove the Web Push connection from MiruShin ID? This keeps alerts on your devices.',
      }),
      'Delete cloud copy',
    )) {
      return;
    }
    await copy.erase();
    if (!_current) return;
    await source.disable();
    if (!_current) return;
    await _refresh();
    _messages.add(contextIfActive('Cloud copy deleted.'));
  }

  Future<void> _sync(bool upload) async {
    final items = await _prepare();
    if (!_current) return;
    for (final item in items) {
      for (final group in item.groups.toList()) {
        if (upload) {
          final local = await item.copy.sync.transfer.capture(group);
          if (!_current) return;
          if (local != null) {
            item.data[group] = local;
            continue;
          }
        } else if (item.data.containsKey(group)) {
          continue;
        }
        item.groups.remove(group);
        _messages.add(
          [_title(group), contextIfActive('No saved connection')].join(' · '),
        );
      }
    }
    items.removeWhere((item) => item.groups.isEmpty);
    if (items.isEmpty || !_current) return;
    final summary = [
      contextIfActive(
        upload
            ? 'Update these groups in the encrypted cloud copy? Other groups stay unchanged.'
            : 'Apply these connections to this device? Matching credentials may be replaced.',
      ),
      '',
      ..._summary(items, restore: !upload),
    ].join('\n');
    if (!await _confirm(
      summary,
      upload ? 'Save encrypted copy' : 'Restore selected',
    )) {
      return;
    }
    // Check all revisions before the first mutation. Each write also uses
    // compare-and-swap, since the RPCs are independent.
    final envelopes = upload
        ? await Future.wait(items.map((item) => item.seal()))
        : <String>[];
    await Future.wait(items.map((item) => item.copy.checkCurrent()));
    for (final (index, item) in items.indexed) {
      if (!_current) return;
      final source = item.copy.sync;
      if (upload) {
        final result = await item.copy.save(envelopes[index]);
        if (!_current) return;
        _copies[source] = result;
        _messages.add(
          [
            if (items.length > 1) _name(source),
            contextIfActive('Encrypted copy saved.'),
          ].join(' · '),
        );
      } else {
        for (final g in item.groups) {
          if (!_current) return;
          String status;
          try {
            await source.transfer.restore(g, item.data[g]!, () => _current);
            status = 'Restored';
          } on DriveLoginRequired {
            status = 'Sign in again to renew access.';
            _login = true;
          } on Object {
            status = 'Could not restore. Check the account or reconnect.';
          }
          _messages.add([_title(g), contextIfActive(status)].join(' · '));
        }
      }
    }
    if (!_current) return;
    _selected
      ..clear()
      ..addAll(_active);
    _key.clear();
    _clearOtherKeys();
    _visible = false;
    for (final item in items) {
      if (_current && item.copy.sync.enabled) await item.copy.sync.sync();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge(_sources),
    builder: (context, _) => _buildSection(context),
  );

  Widget _buildSection(BuildContext context) {
    final automatic = _automatic;
    final busy = _busy || _sources.any((a) => a.running);
    final complete = _copies.length == _sources.length;
    final groups = ConnectionGroup.values
        .where((g) => _copies.keys.any((a) => a.accepts(g)))
        .toSet();
    final all = _selected.containsAll(groups);
    final existing = _copies.values.where((c) => c.exists).toList();
    final enabled =
        !busy &&
        _copies.isNotEmpty &&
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
          : enabled && complete
          ? (_) => _run(() => _configure(true))
          : null,
    );
    return ExpansionTile(
      key: PageStorageKey('encrypted-connections-${widget.owner}'),
      tilePadding: EdgeInsets.zero,
      leading: const Icon(Icons.enhanced_encryption_outlined),
      title: Text(context.t('Encrypted connections')),
      subtitle: Text(
        context.t(
          automatic
              ? 'Automatic sync is on for this device'
              : 'Manual sync with a separate key',
        ),
      ),
      onExpansionChanged: (open) {
        _expanded = open;
        if (_busy) return;
        if (open) {
          // PageStorage can restore the expanded state during build.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_current && _expanded) _run(_refresh);
          });
        } else {
          _clear();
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
            if (_sources.any((a) => a.needsKey))
              Text(
                context.t(
                  'The cloud key changed. Reopen this section to enter the new key.',
                ),
              ),
            if (_sources.any((a) => a.failed))
              Text(
                context.t(
                  'Automatic sync could not finish. Check your connection.',
                ),
              ),
            for (final source in _sources)
              for (final entry in source.issues.entries)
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
            if (_copies.isNotEmpty) ...[
              if (!automatic) ...[
                const SizedBox(height: 14),
                TextField(
                  key: const PageStorageKey('recovery-key'),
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
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _selected.clear();
                          if (!all) _selected.addAll(groups);
                          _clearOtherKeys(unusedOnly: true);
                        }),
                  icon: Icon(all ? Icons.deselect : Icons.select_all),
                  label: Text(context.t(all ? 'Deselect all' : 'Select all')),
                ),
              ),
              for (final g in groups)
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
                    ConnectionGroup.watchParty => Text(
                      context.t(
                        'Worker address, pairing key and connection mode',
                      ),
                    ),
                    ConnectionGroup.legacyWeb => Text(
                      context.t('Worker address and pairing key only'),
                    ),
                    ConnectionGroup.webPush => Text(
                      context.t(
                        'Worker address and pairing key only. Enable alerts separately on each device.',
                      ),
                    ),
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
                          _clearOtherKeys(unusedOnly: true);
                        }),
                ),
              for (final source in _alternates)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: TextField(
                    key: PageStorageKey(source.kind),
                    controller: _otherKeys.putIfAbsent(
                      source,
                      TextEditingController.new,
                    ),
                    enabled: !_busy,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: InputDecoration(
                      labelText: [
                        _name(source),
                        context.t('Recovery key'),
                      ].join(' · '),
                      helperText: context.t(
                        'Leave empty if you used the same recovery key.',
                      ),
                      helperMaxLines: 3,
                    ),
                  ),
                ),
              if (!automatic) toggle,
              if (automatic && complete && !setEquals(_selected, _active))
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
                  if (existing.isNotEmpty)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => _run(() => _erase(existing)),
                      child: Text(context.t('Delete cloud copy')),
                    ),
                ],
              ),
            ],
            if (!busy && !complete)
              TextButton(
                onPressed: () => _run(_refresh),
                child: Text(context.t('Retry')),
              ),
            if (busy) const LinearProgressIndicator(),
            for (final msg in _messages)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Semantics(liveRegion: true, child: Text(msg)),
              ),
            if (_login ||
                _sources.any(
                  (a) => a.issues.containsValue(ConnectionIssue.driveLogin),
                ))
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
