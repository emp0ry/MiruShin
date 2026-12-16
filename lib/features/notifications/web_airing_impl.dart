import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/compact_switch.dart';
import '../profile/application/anilist_user_settings_provider.dart';
import '../settings/application/settings_state.dart';
import '../settings/presentation/widgets/settings_widgets.dart';
import '../tracking/application/anilist_library_provider.dart';
import 'airing_notification_scheduler.dart' show MediaItemSnapshot;
import 'airing_notification_scope.dart';

@JS('miruAiring.status')
external JSString _status();
@JS('miruAiring.viewer')
external JSString _viewer();
@JS('miruAiring.call')
external JSPromise<JSString> _call(JSString op, JSString viewer, JSString json);

final _access = ValueNotifier<String>(_status().toDart);
final _issue = ValueNotifier<bool>(false);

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
  _issue.value = false;
  final result = await _request(enabled ? 'enable' : 'disable', viewer);
  _issue.value = result == 'failed';
  _access.value = _status().toDart;
}

Widget webAiringListener() => const _Listener();
Widget webAiringSetting(bool enabled) => _Setting(enabled);

class _Setting extends ConsumerStatefulWidget {
  const _Setting(this.enabled);
  final bool enabled;

  @override
  ConsumerState<_Setting> createState() => _SettingState();
}

class _SettingState extends ConsumerState<_Setting> {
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
              viewer != null &&
              (access == 'on' || (widget.enabled && access == 'off'));
          return SettingsRow(
            title: 'Episode alerts on this device',
            subtitle: switch (access) {
              'install' =>
                'Add MiruShin to your Home Screen, then open it there to enable notifications.',
              'unavailable' => 'This browser does not support web push.',
              'denied' =>
                'Allow notifications in your browser or device settings, then reopen MiruShin.',
              'busy' => 'Updating notification settings…',
              _ when issue =>
                'Could not update reminders. Check your connection and try again.',
              _ when !widget.enabled =>
                'Turn on Airing Anime Notifications first.',
              'on' =>
                'Open MiruShin regularly to refresh upcoming episodes. Alerts can appear on your lock screen.',
              _ =>
                'Share a browser push address and reminder times with MiruShin. Titles stay on this device.',
            },
            trailing: CompactSwitch(
              value: access == 'on',
              onChanged: canToggle
                  ? (value) => _toggle(viewer.toString(), value)
                  : null,
            ),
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
    ref.read(settingsProvider.notifier).ready.then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  void _changed() {
    _pending?.cancel();
    _refresh?.cancel();
    setState(() => _last = null);
  }

  void _resume() {
    if (_access.value == 'busy') return;
    _access.value = _status().toDart;
    if (_issue.value || _access.value == 'on') _changed();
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
    if (!prefs.airingNotifications) {
      _disable(viewer);
      return empty;
    }
    final folders = ref
        .watch(
          prefs.titleLanguage == 'RUSSIAN'
              ? anilistAnimeRussianListProvider
              : anilistAnimeListProvider,
        )
        .asData
        ?.value;
    if (folders == null) return empty;
    final items = <int, Map<String, Object>>{};
    for (final entry in upcomingAirings(
      folders,
      DateTime.now(),
      prefs.airingNotificationScope,
    )) {
      final media = MediaItemSnapshot.fromEntry(entry);
      final time = entry.airingAt!.millisecondsSinceEpoch;
      items[media.anilistId] = {
        'media': media.anilistId,
        'title': media.title,
        'episode': entry.nextEpisode!,
        'at': ((time + 59999) ~/ 60000) * 60000,
      };
      if (items.length >= 64) break;
    }
    final data = jsonEncode({
      'lang': Localizations.localeOf(context).languageCode,
      'items': items.values.toList(),
    });
    if (_last == data) return empty;
    _last = data;
    _pending?.cancel();
    _pending = Timer(const Duration(milliseconds: 400), () async {
      final result = await _request('sync', viewer, data);
      if (!mounted || data != _last) return;
      _issue.value = result == 'failed';
      if (_issue.value) _last = null;
      _refresh?.cancel();
      _refresh = Timer(
        _issue.value ? const Duration(minutes: 5) : const Duration(hours: 2),
        () {
          if (mounted && _access.value == 'on') {
            ref.invalidate(anilistAnimeListProvider);
            setState(() => _last = null);
          }
        },
      );
    });
    return empty;
  }
}
