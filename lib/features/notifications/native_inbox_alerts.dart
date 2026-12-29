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
import 'inbox_refresh.dart';
import 'ios_alert_settings.dart';
import 'native_push_device.dart';
import 'native_push_settings.dart';

export 'inbox_refresh.dart' show recentInboxEvents;

final _selection = FutureProvider.autoDispose.family<Set<InboxEvent>, int>((
  ref,
  viewer,
) async {
  final prefs = await SharedPreferences.getInstance();
  return InboxEvent.alerts(
    prefs.getStringList(inboxSelectionKey(viewer)) ?? const [],
  );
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
            if (AiringNotificationScheduler.isIOS) const IOSAlertSettings(),
            if (!paired || AiringNotificationScheduler.isIOS)
              InboxAlertSettings(
                backgroundRefresh: AiringNotificationScheduler.isIOS,
                selected: selected ?? const {},
                onSave: selected == null
                    ? null
                    : (events) async {
                        if (events.isNotEmpty) {
                          final allowed =
                              await AiringNotificationScheduler.enableInbox();
                          if (!context.mounted) return false;
                          if (AiringNotificationScheduler.isIOS) {
                            ref.invalidate(iosNotificationAccessProvider);
                          }
                          if (!allowed) return false;
                        }
                        final prefs = await SharedPreferences.getInstance();
                        if (!context.mounted ||
                            ref.read(settingsProvider).anilistViewerId !=
                                viewer) {
                          return false;
                        }
                        if (!await prefs.setInt(
                          inboxCursorKey(viewer),
                          DateTime.now().millisecondsSinceEpoch ~/ 1000,
                        )) {
                          return false;
                        }
                        if (!await prefs.setStringList(
                          inboxSelectionKey(viewer),
                          events.map((e) => e.code).toList(),
                        )) {
                          return false;
                        }
                        if (context.mounted) ref.invalidate(_selection(viewer));
                        return true;
                      },
              ),
            if (!AiringNotificationScheduler.isIOS)
              NativePushSettings(controller, viewer),
            if (AiringNotificationScheduler.isIOS && link?.viewer == viewer)
              ExpansionTile(
                title: const Text('Web Push'),
                subtitle: paired
                    ? Text(
                        context.t(
                          'Web Push is also connected. To avoid duplicate alerts, disconnect it or choose different events.',
                        ),
                      )
                    : null,
                children: [
                  NativePushSettings(controller, viewer),
                  if (paired)
                    InboxAlertSettings(
                      web: true,
                      selected: link.events,
                      onSave: (events) => controller.change(link, events),
                    ),
                ],
              )
            else if (paired && !AiringNotificationScheduler.isIOS)
              InboxAlertSettings(
                web: true,
                selected: link.events,
                onSave: (events) => controller.change(link, events),
              ),
          ],
        );
      },
    );
  }
}

class NativeInboxListener extends ConsumerStatefulWidget {
  const NativeInboxListener(this.open, {super.key});
  final ValueChanged<String> open;
  @override
  ConsumerState<NativeInboxListener> createState() =>
      _NativeInboxListenerState();
}

class _NativeInboxListenerState extends ConsumerState<NativeInboxListener> {
  late final AppLifecycleListener _lifecycle;
  bool _ready = false;
  String? _pendingTap;
  int? _viewer;
  final _inbox = GlobalKey<_CheckInboxState>();

  void _refresh() {
    if (!mounted || !_ready) return;
    final settings = ref.read(settingsProvider);
    if (AiringNotificationScheduler.isIOS) {
      final viewer = settings.hasAniListSession
          ? settings.anilistViewerId
          : null;
      if (viewer != _viewer || viewer == null) {
        _viewer = viewer;
        AiringNotificationScheduler.cancelAll(includeDelivered: true).ignore();
      }
      ref.invalidate(iosNotificationAccessProvider);
    }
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
    AiringNotificationScheduler.onTap = _open;
    if (AiringNotificationScheduler.isIOS) {
      AiringNotificationScheduler.iosNotifications.setMethodCallHandler((
        call,
      ) async {
        if (call.method != 'refresh') return false;
        final state = _inbox.currentState;
        return state != null && await state._check(background: true);
      });
    }
    unawaited(_checkLaunch());
  }

  Future<void> _checkLaunch() async {
    await ref.read(settingsProvider.notifier).ready;
    if (!mounted) return;
    _viewer = ref.read(settingsProvider).anilistViewerId;
    setState(() => _ready = true);
    _refresh();
    if (!ref.read(settingsProvider).hasAniListSession) return;
    String? launch;
    try {
      launch = await AiringNotificationScheduler.launchRoute();
    } on Object {
      // Notification support is optional.
    }
    final route = _pendingTap ?? launch;
    _pendingTap = null;
    if (route != null) _open(route);
  }

  void _open(String route) {
    if (!mounted) return;
    if (!_ready) {
      _pendingTap = route;
      return;
    }
    if (ref.read(settingsProvider).hasAniListSession) widget.open(route);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    AiringNotificationScheduler.onTap = null;
    if (AiringNotificationScheduler.isIOS) {
      AiringNotificationScheduler.iosNotifications.setMethodCallHandler(null);
    }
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
    if (!_ready || !settings.hasAniListSession || viewer == null) {
      return const SizedBox.shrink();
    }
    if (AiringNotificationScheduler.isIOS) {
      final access = ref.watch(iosNotificationAccessProvider);
      if (access.value != NotificationAccess.allowed) {
        return const SizedBox.shrink();
      }
      ref.watch(iosAiringRemindersProvider);
    }
    final selected = ref.watch(_selection(viewer)).asData?.value;
    if (selected == null || selected.isEmpty) return const SizedBox.shrink();
    if (AiringNotificationScheduler.isIOS) {
      return _CheckInbox(viewer, selected, key: _inbox);
    }
    final controller = ref.watch(nativePushProvider);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final link = controller.value;
        if (link != null && link.viewer == viewer && link.ready) {
          return const SizedBox.shrink();
        }
        return _CheckInbox(viewer, selected, key: _inbox);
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
    if (AiringNotificationScheduler.isIOS) {
      AiringNotificationScheduler.iosNotifications
          .invokeMethod<void>('setRefresh', true)
          .ignore();
    }
    _lifecycle = AppLifecycleListener(onResume: () => _check());
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => _check());
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didUpdateWidget(_CheckInbox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewer != widget.viewer ||
        oldWidget.selected != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _check());
    }
  }

  @override
  void dispose() {
    if (AiringNotificationScheduler.isIOS) {
      AiringNotificationScheduler.iosNotifications
          .invokeMethod<void>('setRefresh', false)
          .ignore();
    }
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<bool> _check({bool background = false}) async {
    if (_busy || !mounted) return false;
    final viewer = widget.viewer;
    final selected = widget.selected;
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    bool active() {
      if (!mounted || viewer != widget.viewer || selected != widget.selected) {
        return false;
      }
      if (background) {
        if (DateTime.now().isAfter(deadline)) return false;
      } else if (WidgetsBinding.instance.lifecycleState !=
          AppLifecycleState.resumed) {
        return false;
      }
      final settings = ref.read(settingsProvider);
      final link = AiringNotificationScheduler.isIOS
          ? null
          : ref.read(nativePushProvider).value;
      return settings.hasAniListSession &&
          settings.anilistViewerId == viewer &&
          !(link != null && link.viewer == viewer && link.ready) &&
          identical(ref.read(_selection(viewer)).asData?.value, selected);
    }

    if (!active()) return false;
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || !active()) return false;
      return await checkInboxEvents(
        prefs: prefs,
        viewer: viewer,
        selected: selected,
        client: ref.read(anilistApiClientProvider),
        active: active,
        translate: AppLocalizations.of(context).t,
      );
    } on Object {
      // Retry next time without advancing the cursor or logging private data.
      return false;
    } finally {
      _busy = false;
    }
  }
}
