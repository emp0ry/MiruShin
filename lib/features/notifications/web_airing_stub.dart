import 'package:flutter/widgets.dart';

import 'airing_notification_scheduler.dart';
import 'native_inbox_alerts.dart';

Widget notificationListener(VoidCallback open) =>
    AiringNotificationScheduler.isSupported
    ? NativeInboxListener(open)
    : const SizedBox.shrink();
Widget deviceAlertSettings() => const NativeInboxSettings();
Widget webPushWorkerSetting() => const SizedBox.shrink();

Future<Map<String, dynamic>?> readWebPushPairing() async => null;

Future<void> restoreWebPushPairing(
  String origin,
  String key,
  bool Function() current,
) async => throw UnsupportedError('Web Push');
