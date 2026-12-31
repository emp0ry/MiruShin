import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/constants/app_constants.dart';
import '../data/ios_update_installer.dart';
import '../data/ios_update_installer.dart'
    if (dart.library.io) '../data/ios_update_installer_io.dart'
    as platform;
import '../domain/ios_update_models.dart';
import '../domain/update_models.dart';

const iosMethodKey = 'ios.update.method.v1';
const iosPendingKey = 'ios.update.pendingVersion.v1';

final iosUpdateInstallerProvider = Provider<IosUpdateInstaller?>(
  (ref) => platform.createIosUpdateInstaller(),
);

final iosDetectionProvider = FutureProvider<IosDetection>((ref) async {
  final installer = ref.watch(iosUpdateInstallerProvider)!;
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  return installer.detect().timeout(const Duration(seconds: 5));
});

final iosPlanProvider = FutureProvider<IosUpdatePlan>((ref) async {
  final installer = ref.watch(iosUpdateInstallerProvider)!;
  final detection = await ref.watch(iosDetectionProvider.future);
  if (!installer.independent || detection.managed) {
    return IosUpdatePlan(detection, IosMethod.automatic);
  }
  final prefs = await SharedPreferences.getInstance();
  final key = prefs.get(iosMethodKey);
  // The retired preference always opened LiveContainer, even if only the
  // host signer was detected. Keep that destination for existing users.
  final preferred = key == 'liveSideStore'
      ? IosMethod.liveContainer
      : IosMethod.values.where((m) => m.name == key).firstOrNull ??
            IosMethod.automatic;
  final method = IosUpdatePlan(detection, preferred).allows(preferred)
      ? preferred
      : IosMethod.automatic;
  final value = prefs.get(iosPendingKey);
  final pending = value is String && stableTag.hasMatch('v$value')
      ? value
      : null;
  final current = AppConstants.appVersion;
  if (pending != null &&
      (current == pending ||
          current.split('+').first == pending ||
          isNewerVersion(current, pending))) {
    await prefs.remove(iosPendingKey);
    await installer.clearCache().catchError((Object _) {});
    return IosUpdatePlan(detection, method, confirmed: current);
  }
  return IosUpdatePlan(detection, method, pending: pending);
});

Future<void> selectIosMethod(WidgetRef ref, IosMethod method) async {
  final plan = ref.read(iosPlanProvider).asData?.value;
  if (plan == null ||
      !plan.allows(method) ||
      ref.read(iosUpdateInstallerProvider)?.independent != true) {
    return;
  }
  final prefs = await SharedPreferences.getInstance();
  if (!await prefs.setString(iosMethodKey, method.name)) {
    throw StateError('Could not save update method.');
  }
  if (ref.context.mounted) ref.invalidate(iosPlanProvider);
}
