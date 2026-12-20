import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/localization/app_localizations.dart';
import '../metadata/application/metadata_providers.dart';
import '../settings/application/settings_state.dart';
import 'airing_notification_scheduler.dart';
import 'inbox_alert_settings.dart';
import 'inbox_event.dart';
import 'native_push_device.dart';
import 'native_push_settings.dart';

String _key(int id) => 'anilist.inboxAlerts.$id';
String _cursor(int id) => 'anilist.inboxCursor.$id';

final _selection = FutureProvider.autoDispose.family<Set<InboxEvent>, int>((
  ref,
  viewer,
) async {
  final prefs = await SharedPreferences.getInstance();
  return InboxEvent.alerts(prefs.getStringList(_key(viewer)) ?? const []);
});

class NativeInboxSettings extends ConsumerWidget {
  const NativeInboxSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewer = ref.watch(settingsProvider).anilistViewerId;
    if (viewer == null || !AiringNotificationScheduler.isSupported) {
      return const SizedBox.shrink();
    }
    final selected = ref.watch(_selection(viewer)).asData?.value;
    final controller = ref.watch(nativePushProvider);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final link = controller.value;
        final paired = link != null && link.viewer == viewer && link.ready;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NativePushSettings(controller, viewer),
            if (paired)
              InboxAlertSettings(
                web: true,
                selected: link.events,
                onSave: (events) => controller.change(link, events),
              )
            else
              InboxAlertSettings(
                selected: selected ?? const {},
                onSave: selected == null
                    ? null
                    : (events) async {
                        if (events.isNotEmpty &&
                            !await AiringNotificationScheduler.enableInbox()) {
                          return false;
                        }
                        final prefs = await SharedPreferences.getInstance();
                        if (!context.mounted ||
                            ref.read(settingsProvider).anilistViewerId !=
                                viewer) {
                          return false;
                        }
                        if (!await prefs.setInt(
                          _cursor(viewer),
                          DateTime.now().millisecondsSinceEpoch ~/ 1000,
                        )) {
                          return false;
                        }
                        if (!await prefs.setStringList(
                          _key(viewer),
                          events.map((e) => e.code).toList(),
                        )) {
                          return false;
                        }
                        if (context.mounted) ref.invalidate(_selection(viewer));
                        return true;
                      },
              ),
          ],
        );
      },
    );
  }
}

class NativeInboxListener extends ConsumerStatefulWidget {
  const NativeInboxListener(this.open, {super.key});
  final VoidCallback open;
  @override
  ConsumerState<NativeInboxListener> createState() =>
      _NativeInboxListenerState();
}

class _NativeInboxListenerState extends ConsumerState<NativeInboxListener> {
  late final AppLifecycleListener _lifecycle;
  bool _ready = false;
  void _refresh() {
    if (!mounted || !_ready) return;
    final settings = ref.read(settingsProvider);
    unawaited(
      ref
          .read(nativePushProvider)
          .activate(
            settings.hasAniListSession ? settings.anilistViewerId : null,
          ),
    );
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    AiringNotificationScheduler.openInbox = _open;
    unawaited(_checkLaunch());
  }

  Future<void> _checkLaunch() async {
    await ref.read(settingsProvider.notifier).ready;
    if (!mounted) return;
    _ready = true;
    _refresh();
    if (!ref.read(settingsProvider).hasAniListSession) return;
    try {
      if (await AiringNotificationScheduler.launchedFromInbox()) _open();
    } on Object {
      // Notification support is optional.
    }
  }

  void _open() {
    if (mounted && ref.read(settingsProvider).hasAniListSession) widget.open();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    AiringNotificationScheduler.openInbox = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      settingsProvider.select((s) => (s.hasAniListSession, s.anilistViewerId)),
      (_, _) => _refresh(),
    );
    final settings = ref.watch(settingsProvider);
    final viewer = settings.anilistViewerId;
    if (!settings.hasAniListSession || viewer == null) {
      return const SizedBox.shrink();
    }
    final selected = ref.watch(_selection(viewer)).asData?.value;
    if (selected == null || selected.isEmpty) return const SizedBox.shrink();
    final controller = ref.watch(nativePushProvider);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final link = controller.value;
        if (link != null && link.viewer == viewer && link.ready) {
          return const SizedBox.shrink();
        }
        return _CheckInbox(viewer, selected, key: ObjectKey(selected));
      },
    );
  }
}

class _CheckInbox extends ConsumerStatefulWidget {
  const _CheckInbox(this.viewer, this.selected, {super.key});
  final int viewer;
  final Set<InboxEvent> selected;
  @override
  ConsumerState<_CheckInbox> createState() => _CheckInboxState();
}

class _CheckInboxState extends ConsumerState<_CheckInbox> {
  late final Timer _timer;
  late final AppLifecycleListener _lifecycle;
  bool _busy = false;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _check);
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => _check());
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  bool get _active =>
      mounted &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ref.read(settingsProvider).hasAniListSession &&
      ref.read(settingsProvider).anilistViewerId == widget.viewer &&
      identical(
        ref.read(_selection(widget.viewer)).asData?.value,
        widget.selected,
      );

  Future<void> _check() async {
    if (_busy || !_active) return;
    _busy = true;
    try {
      final key = _cursor(widget.viewer);
      final prefs = await SharedPreferences.getInstance();
      if (!_active) return;
      final last = prefs.getInt(key);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (last == null) {
        await prefs.setInt(key, now);
        return;
      }
      final client = ref.read(anilistApiClientProvider);
      final items = await client.notificationAlerts(
        widget.viewer,
        widget.selected.map((event) => event.code).toList(),
      );
      if (!_active || prefs.getInt(key) != last) return;
      final matches = recentInboxEvents(items, widget.selected, last);
      if (mounted && matches.isNotEmpty) {
        await AiringNotificationScheduler.showInbox(
          context.t(
            matches.length == 1
                ? matches.single.label
                : 'New AniList notifications',
          ),
        );
      }
      if (_active && prefs.getInt(key) == last && matches.isNotEmpty) {
        final latest = items
            .map((item) => item['createdAt'])
            .whereType<int>()
            .reduce((a, b) => a > b ? a : b);
        await prefs.setInt(key, latest);
      }
    } on Object {
      // Retry next time without advancing the cursor or logging private data.
    } finally {
      _busy = false;
    }
  }
}

Set<InboxEvent> recentInboxEvents(
  List<Map<String, dynamic>> items,
  Set<InboxEvent> selected,
  int last,
) {
  final codes = <String>{
    for (final item in items)
      if (item['createdAt'] is int &&
          (item['createdAt'] as int) > last &&
          item['type'] is String)
        item['type'] as String,
  };
  return InboxEvent.alerts(codes).intersection(selected);
}
