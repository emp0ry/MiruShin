import 'package:flutter/widgets.dart';

Widget webAiringListener() => const SizedBox.shrink();
Widget webAiringSetting(bool enabled) => const SizedBox.shrink();
Widget webPushWorkerSetting() => const SizedBox.shrink();

Future<Map<String, dynamic>?> readWebPushPairing() async => null;

Future<void> restoreWebPushPairing(
  String origin,
  String key,
  bool Function() current,
) async => throw UnsupportedError('Web Push');
