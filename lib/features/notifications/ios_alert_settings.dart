import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localization/app_localizations.dart';
import '../profile/application/anilist_user_settings_provider.dart';
import '../settings/application/settings_state.dart';
import '../settings/presentation/widgets/settings_widgets.dart';
import '../tracking/application/tracker_library_provider.dart';
import 'airing_notification_scheduler.dart';

final iosNotificationAccessProvider = FutureProvider.autoDispose(
  (_) => AiringNotificationScheduler.iosAccess(),
);

/// The board and library now refresh the local tracker database directly.
/// Keep reminders up to date even when the old collection screen never opens.
final iosAiringRemindersProvider = Provider.autoDispose<void>((ref) {
  final settings = ref.watch(settingsProvider);
  if (!settings.hasAniListSession || settings.anilistViewerId == null) return;
  final options = ref.watch(aniListUserSettingsProvider).asData?.value;
  if (options == null ||
      (options.viewerId != null &&
          options.viewerId != settings.anilistViewerId)) {
    return;
  }
  if (!options.airingNotifications) {
    AiringNotificationScheduler.cancelAll().ignore();
    return;
  }
  final library = ref.watch(trackerLocalAnimeLibraryProvider).asData?.value;
  if (library == null || !library.canonical) return;
  AiringNotificationScheduler.syncAnimeList(
    library.folders,
    enabled: true,
    scope: options.airingNotificationScope,
    locale: settings.appLocale,
  ).ignore();
});

class IOSAlertSettings extends ConsumerStatefulWidget {
  const IOSAlertSettings({super.key});

  @override
  ConsumerState<IOSAlertSettings> createState() => _IOSAlertSettingsState();
}

class _IOSAlertSettingsState extends ConsumerState<IOSAlertSettings> {
  bool busy = false;
  bool failed = false;

  Future<void> _act(NotificationAccess? access) async {
    setState(() {
      busy = true;
      failed = false;
    });
    var success = false;
    try {
      switch (access) {
        case NotificationAccess.allowed:
          success = await AiringNotificationScheduler.showInbox(
            context.t('Test notification sent'),
            test: true,
          );
        case NotificationAccess.denied:
          success = await AiringNotificationScheduler.openIOSSettings();
        case NotificationAccess.undecided:
          await AiringNotificationScheduler.enableInbox();
          // A refusal is a valid decision. Show the Settings link instead.
          success = true;
        case null:
          success = true;
      }
    } on Object {
      // Do not surface native platform errors in the profile.
    }
    if (!mounted) return;
    if (access != NotificationAccess.allowed || !success) {
      ref.invalidate(iosNotificationAccessProvider);
    }
    setState(() {
      failed = !success;
      busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(iosNotificationAccessProvider);
    final access = state.asData?.value;
    final pending = busy || state.isLoading;
    final label = switch (access) {
      NotificationAccess.allowed => 'Send test notification',
      NotificationAccess.denied => 'Open iOS Settings',
      NotificationAccess.undecided => 'Allow notifications',
      null => state.hasError ? 'Retry' : 'Updating notification settings…',
    };
    return SettingsRow(
      title: 'Notifications on this device',
      subtitle: failed || state.hasError
          ? 'Could not update device notifications. Try again.'
          : access == NotificationAccess.denied
          ? 'Allow notifications for MiruShin in iOS Settings.'
          : 'iOS can deliver scheduled episode reminders even when MiruShin is closed.',
      trailing: FilledButton.tonalIcon(
        icon: Icon(
          access == NotificationAccess.denied
              ? Icons.settings_outlined
              : Icons.notifications_active_outlined,
        ),
        label: Text(context.t(label)),
        onPressed: pending ? null : () => _act(access),
      ),
    );
  }
}
