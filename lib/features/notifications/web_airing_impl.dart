import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localization/app_localizations.dart';
import '../../core/platform/url_opener.dart';
import '../../core/widgets/compact_switch.dart';
import '../../core/widgets/worker_pairing_form.dart';
import '../mirushin_id/application/mirushin_id_controller.dart';
import '../profile/application/anilist_user_settings_provider.dart';
import '../settings/application/settings_state.dart';
import '../settings/presentation/widgets/settings_widgets.dart';
import '../tracking/application/anilist_library_provider.dart';
import 'airing_notification_scheduler.dart' show MediaItemSnapshot;
import 'airing_notification_scope.dart';
import 'inbox_alert_settings.dart';
import 'inbox_event.dart';

@JS('miruAiring.status')
external JSString _status();
@JS('miruAiring.address')
external JSString _address();
@JS('miruAiring.viewer')
external JSString _viewer();
@JS('miruAiring.events')
external JSString _events();
@JS('miruAiring.call')
external JSPromise<JSString> _call(
  JSString op,
  JSString viewer,
  JSString json, [
  JSFunction current,
]);

enum _Issue { enable, disable, sync }

final _access = ValueNotifier<String>(_status().toDart);
final _issue = ValueNotifier<_Issue?>(null);

// Only read the two portable fields for an explicit encrypted transfer.
// Keep the subscription, VAPID key, viewer and schedule out of MiruShin ID.
Future<Map<String, dynamic>?> readWebPushPairing() async {
  final raw = await _request('export', '');
  if (raw.isEmpty) return null;
  final conf = jsonDecode(raw) as Map<String, dynamic>;
  final address = _address().toDart;
  if (address.isEmpty || address != conf['origin']) {
    throw const FormatException();
  }
  return {'origin': address, 'key': conf['key'] as String};
}

Future<void> restoreWebPushPairing(
  String origin,
  String key,
  bool Function() current,
) async {
  if (origin.isEmpty || !RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
    throw const FormatException();
  }
  if (!current() || _access.value == 'busy') throw StateError('Unavailable');
  _access.value = 'busy';
  try {
    final result = (await _call(
      'restore'.toJS,
      ''.toJS,
      jsonEncode({'address': origin, 'key': key}).toJS,
      (() => current().toJS).toJS,
    ).toDart).toDart;
    if (result != 'restored' || !current()) {
      throw StateError('Web Push restore failed');
    }
    _issue.value = null;
  } finally {
    _access.value = _status().toDart;
  }
}

Future<String> _request(
  String action,
  String viewer, [
  String data = '',
]) async {
  try {
    return (await _call(action.toJS, viewer.toJS, data.toJS).toDart).toDart;
  } on Object {
    return 'failed';
  }
}

Future<void> _toggle(String viewer, bool enabled) async {
  if (_access.value == 'busy') return;
  _access.value = 'busy';
  _issue.value = null;
  final result = await _request(enabled ? 'enable' : 'disable', viewer);
  if (result == 'failed') {
    _issue.value = enabled ? _Issue.enable : _Issue.disable;
  }
  _access.value = _status().toDart;
}

Widget notificationListener(ValueChanged<String> open) => const _Listener();
Widget deviceAlertSettings() => const _Setting();

Widget webPushWorkerSetting() => ValueListenableBuilder(
  valueListenable: _access,
  builder: (context, access, _) {
    final address = _address().toDart;
    return SettingsRow(
      title: 'Web Push',
      subtitle: address.isEmpty
          ? 'Connect a personal Cloudflare Worker for push alerts.'
          : address,
      trailing: _setupButton(context, access),
    );
  },
);

Widget _setupButton(BuildContext context, String access) => OutlinedButton.icon(
  icon: const Icon(Icons.notifications_outlined),
  onPressed: access == 'busy'
      ? null
      : () => showDialog<void>(
          context: context,
          builder: (_) => const _PushSetup(),
        ),
  label: const Text('Web Push'),
);

class _PushSetup extends ConsumerStatefulWidget {
  const _PushSetup();
  @override
  ConsumerState<_PushSetup> createState() => _PushSetupState();
}

class _PushSetupState extends ConsumerState<_PushSetup> {
  bool busy = false;
  bool hasError = false;
  String? message;

  void notify(String? text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      message = text;
      hasError = error;
    });
  }

  Future<bool> save(
    String address,
    String key, {
    bool disconnect = false,
  }) async {
    if (_access.value == 'busy') return false;
    _access.value = 'busy';
    setState(() {
      busy = true;
      message = null;
    });
    final sync = ref.read(mirushinIdProvider)?.pushAutomatic;
    final result = await _request(
      disconnect ? 'disconnect' : 'connect',
      '',
      jsonEncode({'address': address, 'key': key}),
    );
    _access.value = _status().toDart;
    final failure = switch (result) {
      'address' => 'Enter your HTTPS workers.dev address without a path.',
      'key' => 'Check the pairing key and the Worker secret.',
      'network' =>
        'Could not reach your Worker. Check the address and deployment.',
      'limited' => 'Too many requests. Try again later.',
      'storage' =>
        'Browser storage is full or unavailable. Allow site data or free up space and retry.',
      'subscription' =>
        'Worker verified. Could not remove the previous push subscription. Check notification settings and try again.',
      'failed' =>
        disconnect
            ? 'Could not turn off alerts on this device. Check your browser notification settings.'
            : 'Could not finish Web Push setup. Reopen MiruShin and try again.',
      _ => null,
    };
    if (failure == null) {
      if (disconnect || key.isNotEmpty) sync?.changed();
      _issue.value = null;
      if (_access.value == 'off') unawaited(_request('prepare', ''));
    }
    if (mounted) {
      busy = false;
      notify(
        failure ??
            (disconnect
                ? 'Worker disconnected.'
                : result == 'off'
                ? 'Worker verified. Turn on push alerts in your AniList profile settings.'
                : 'Worker verified.'),
        error: failure != null,
      );
    }
    return failure == null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final address = _address().toDart;
    final guide = switch (Localizations.localeOf(context).languageCode) {
      'ru' => 'README.ru.md',
      'ja' => 'README.ja.md',
      _ => 'README.md',
    };
    return AlertDialog(
      scrollable: true,
      title: Row(
        children: [
          const Expanded(child: Text('Web Push')),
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
                'Your Worker receives the browser push address and reminder times. Titles and posters stay on this device.',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.t(
                'Use only a Worker you control. The key stays in this browser unless you choose encrypted sync in MiruShin ID.',
              ),
            ),
            const SizedBox(height: 16),
            WorkerPairingForm(
              kind: WorkerKind.push,
              address: address.isEmpty ? null : address,
              connected: address.isNotEmpty,
              busy: busy,
              onConnect: save,
              onDisconnect: () => save('', '', disconnect: true),
              onNotice: notify,
              guide: TextButton.icon(
                icon: const Icon(Icons.menu_book_outlined),
                label: Text(context.t('Setup guide')),
                onPressed: () => openExternalUrl(
                  'https://github.com/emp0ry/MiruShin/blob/main/airing-push/$guide',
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
          ],
        ),
      ),
    );
  }
}

class _Setting extends ConsumerStatefulWidget {
  const _Setting();

  @override
  ConsumerState<_Setting> createState() => _SettingState();
}

class _SettingState extends ConsumerState<_Setting> {
  Future<bool> _saveEvents(int viewer, Set<InboxEvent> events) async {
    if (!mounted ||
        _access.value != 'on' ||
        ref.read(settingsProvider).anilistViewerId != viewer) {
      return false;
    }
    final data = jsonEncode({
      'lang': Localizations.localeOf(context).languageCode,
      'label': context.t(
        events.length == 1 ? events.single.label : 'New AniList notifications',
      ),
      'types': [
        for (final e in InboxEvent.values)
          if (events.contains(e)) e.code,
      ],
    });
    _access.value = 'busy';
    try {
      return await _request('events', viewer.toString(), data) == 'on';
    } finally {
      _access.value = _status().toDart;
    }
  }

  @override
  void initState() {
    super.initState();
    if (_status().toDart == 'off') {
      // Prepare without requesting permission. Safari needs subscribe() to
      // execute immediately inside the following user gesture.
      unawaited(_request('prepare', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewer = ref.watch(settingsProvider).anilistViewerId;
    return ValueListenableBuilder(
      valueListenable: _access,
      builder: (context, access, child) => ValueListenableBuilder(
        valueListenable: _issue,
        builder: (context, issue, child) {
          final canToggle =
              viewer != null && (access == 'on' || access == 'off');
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SettingsRow(
                title: 'Push alerts on this device',
                subtitle: switch (access) {
                  'install' =>
                    'Add MiruShin to your Home Screen, then open it there to enable notifications.',
                  'unavailable' => 'This browser does not support web push.',
                  'denied' =>
                    'Allow notifications in your browser or device settings, then reopen MiruShin.',
                  'unpaired' =>
                    'Connect a personal Cloudflare Worker for push alerts.',
                  'busy' => 'Updating notification settings…',
                  _ when issue == _Issue.enable =>
                    'Could not register this device for push alerts. Try enabling alerts again.',
                  _ when issue == _Issue.disable =>
                    'Could not turn off alerts on this device. Check your browser notification settings.',
                  _ when issue == _Issue.sync =>
                    'Could not update alerts. MiruShin will retry automatically.',
                  'on' =>
                    'Open MiruShin regularly to refresh upcoming episodes. Alerts can appear on your lock screen.',
                  _ =>
                    'Your Worker receives the browser push address and reminder times. Titles and posters stay on this device.',
                },
                trailing: CompactSwitch(
                  value: access == 'on',
                  onChanged: canToggle
                      ? (value) => _toggle(viewer.toString(), value)
                      : null,
                ),
              ),
              if (access != 'install' && access != 'unavailable')
                _setupButton(context, access),
              if (viewer != null &&
                  access == 'on' &&
                  _viewer().toDart == viewer.toString())
                InboxAlertSettings(
                  web: true,
                  selected: InboxEvent.alerts(
                    (jsonDecode(_events().toDart) as List).whereType<String>(),
                  ),
                  onSave: (events) => _saveEvents(viewer, events),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Listener extends ConsumerStatefulWidget {
  const _Listener();

  @override
  ConsumerState<_Listener> createState() => _ListenerState();
}

class _ListenerState extends ConsumerState<_Listener> {
  bool _ready = false;
  String? _last;
  Timer? _pending;
  Timer? _refresh;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _access.addListener(_changed);
    _lifecycle = AppLifecycleListener(onResume: _resume);
    ref.read(settingsProvider.notifier).ready.then((_) async {
      if (!mounted) return;
      await _resume();
      if (mounted) setState(() => _ready = true);
    });
  }

  void _changed() {
    _pending?.cancel();
    _refresh?.cancel();
    setState(() => _last = null);
  }

  Future<void> _resume() async {
    if (_access.value == 'busy') return;
    await _request('refresh', '');
    if (!mounted || _access.value == 'busy') return;
    _access.value = _status().toDart;
    if (_issue.value != null || _access.value == 'on') _changed();
  }

  @override
  void dispose() {
    _access.removeListener(_changed);
    _lifecycle.dispose();
    _pending?.cancel();
    _refresh?.cancel();
    super.dispose();
  }

  void _disable(String viewer) {
    _pending?.cancel();
    _refresh?.cancel();
    _last = null;
    _pending = Timer(Duration.zero, () {
      if (mounted && _viewer().toDart == viewer) {
        unawaited(_toggle(viewer, false));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    const empty = SizedBox.shrink();
    if (!_ready || _access.value == 'busy') return empty;
    final viewer = _viewer().toDart;
    if (viewer.isEmpty) return empty;
    final settings = ref.watch(settingsProvider);
    if (!settings.hasAniListSession ||
        settings.anilistViewerId.toString() != viewer ||
        _status().toDart != 'on') {
      _disable(viewer);
      return empty;
    }
    final prefs = ref.watch(aniListUserSettingsProvider).asData?.value;
    if (prefs == null) return empty;
    final folders = !prefs.airingNotifications
        ? null
        : ref
              .watch(
                prefs.titleLanguage == 'RUSSIAN'
                    ? anilistAnimeRussianListProvider
                    : anilistAnimeListProvider,
              )
              .asData
              ?.value;
    if (prefs.airingNotifications && folders == null) return empty;
    final items = <int, Map<String, Object>>{};
    for (final entry in upcomingAirings(
      folders ?? const [],
      DateTime.now(),
      prefs.airingNotificationScope,
    )) {
      final media = MediaItemSnapshot.fromEntry(entry);
      final time = entry.airingAt!.millisecondsSinceEpoch;
      items[media.anilistId] = {
        'media': media.anilistId,
        'title': media.title,
        if (media.posterUrl.isNotEmpty) 'poster': media.posterUrl,
        'episode': entry.nextEpisode!,
        'at': ((time + 59999) ~/ 60000) * 60000,
      };
      if (items.length >= 64) break;
    }
    final data = jsonEncode({
      'lang': Localizations.localeOf(context).languageCode,
      'items': items.values.toList(),
      if (!prefs.airingNotifications) 'off': true,
    });
    if (_last == data) return empty;
    _last = data;
    _pending?.cancel();
    _pending = Timer(const Duration(milliseconds: 400), () async {
      final result = await _request('sync', viewer, data);
      if (!mounted || data != _last) return;
      final failed = result == 'failed';
      _issue.value = failed ? _Issue.sync : null;
      if (failed) _last = null;
      _refresh?.cancel();
      _refresh = Timer(
        failed ? const Duration(minutes: 5) : const Duration(hours: 2),
        () {
          if (mounted && _access.value == 'on') {
            if (prefs.airingNotifications) {
              ref.invalidate(anilistAnimeListProvider);
            }
            setState(() => _last = null);
          }
        },
      );
    });
    return empty;
  }
}
