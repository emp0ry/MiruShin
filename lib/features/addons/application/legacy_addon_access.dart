import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/content/distribution_profile.dart';
import '../../../core/utils/serial_async_executor.dart';

const bool legacyRuntimeIncluded = true;

const bool legacyWebAvailable =
    kIsWeb && DistributionProfile.current == DistributionProfile.officialWeb;

final bool legacyAddonBuildAvailable =
    legacyWebAvailable ||
    legacyRuntimeIncluded &&
        !kIsWeb &&
        const bool.fromEnvironment(
          'MIRUSHIN_LEGACY_ADDONS',
          defaultValue: true,
        ) &&
        DistributionProfile.current.allowsExecutableAddons;

final legacyAddonAccessProvider =
    AsyncNotifierProvider<LegacyAddonAccess, LegacyAddonConsent>(
      LegacyAddonAccess.new,
    );

class LegacyAddonConsent {
  const LegacyAddonConsent({
    this.enabled = false,
    this.reviewed = false,
    this.addonIds = const {},
  });

  final bool enabled;
  final bool reviewed;
  final Set<String> addonIds;

  bool allows(String id) =>
      legacyAddonBuildAvailable && enabled && addonIds.contains(id);
}

class LegacyAddonAccess extends AsyncNotifier<LegacyAddonConsent> {
  static const String _enabledKey = 'legacyAddons.enabled.v1';
  static const String _acknowledgedKey = 'legacyAddons.acknowledgedIds.v1';
  final SerialAsyncExecutor _writes = SerialAsyncExecutor();

  @override
  Future<LegacyAddonConsent> build() async {
    if (!legacyAddonBuildAvailable) return const LegacyAddonConsent();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final bool? enabled = prefs.getBool(_enabledKey);
    return LegacyAddonConsent(
      enabled: enabled == true,
      reviewed: enabled != null,
      addonIds: Set.unmodifiable(
        prefs.getStringList(_acknowledgedKey) ?? const [],
      ),
    );
  }

  Future<void> setEnabled(
    bool value, {
    Iterable<String> acknowledged = const [],
  }) => _writes.run(() async {
    if (!legacyAddonBuildAvailable) return;
    final LegacyAddonConsent previous = await future;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final Set<String> ids = {...previous.addonIds, ...acknowledged};
    if (!value) {
      state = AsyncData(
        LegacyAddonConsent(
          reviewed: previous.reviewed,
          addonIds: previous.addonIds,
        ),
      );
    }
    if (value && !await prefs.setStringList(_acknowledgedKey, ids.toList())) {
      throw StateError('Could not save Legacy addon acknowledgment.');
    }
    if (!await prefs.setBool(_enabledKey, value)) {
      throw StateError('Could not save the Legacy Engine setting.');
    }
    state = AsyncData(
      LegacyAddonConsent(
        enabled: value,
        reviewed: true,
        addonIds: value ? ids : previous.addonIds,
      ),
    );
  });

  Future<void> acknowledge(Iterable<String> addonIds) => _writes.run(() async {
    final LegacyAddonConsent current = await future;
    if (!legacyAddonBuildAvailable) {
      throw StateError('Legacy addons are unavailable in this build.');
    }
    final Set<String> next = {...current.addonIds, ...addonIds};
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!await prefs.setStringList(_acknowledgedKey, next.toList())) {
      throw StateError('Could not save Legacy addon acknowledgment.');
    }
    state = AsyncData(
      LegacyAddonConsent(
        enabled: current.enabled,
        reviewed: current.reviewed,
        addonIds: next,
      ),
    );
  });
}
