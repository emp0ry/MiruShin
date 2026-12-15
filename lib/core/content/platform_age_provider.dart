import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'age_assurance.dart';
import 'distribution_profile.dart';

final platformAgeProvider = AsyncNotifierProvider<PlatformAge, AgeAssurance>(
  PlatformAge.new,
);

class PlatformAge extends AsyncNotifier<AgeAssurance> {
  static const _channel = MethodChannel('mirushin/age_assurance');
  bool _requesting = false;

  @override
  Future<AgeAssurance> build() {
    if (!DistributionProfile.current.hasNativeAgeProvider) {
      return Future.value(AgeAssurance.unknown);
    }
    final lifecycle = AppLifecycleListener(
      onResume: () {
        if (!_requesting) ref.invalidateSelf();
      },
    );
    ref.onDispose(lifecycle.dispose);
    return _read('status');
  }

  Future<void> request() async {
    if (!DistributionProfile.current.hasNativeAgeProvider ||
        state.isLoading ||
        _requesting) {
      return;
    }
    final previouslyRestricted = state.value?.restrictsMature == true;
    _requesting = true;
    final age = await _read('request');
    _requesting = false;
    if (!ref.mounted) return;
    state = AsyncData(
      previouslyRestricted &&
              age.band == AgeBand.unknown &&
              !age.verificationRequired
          ? const AgeAssurance(
              AgeBand.unknown,
              AgeAssuranceSource.none,
              verificationRequired: true,
            )
          : age,
    );
  }

  Future<AgeAssurance> _read(String method) async {
    try {
      return AgeAssurance.fromPlatform(
        await _channel.invokeMethod<String>(method),
      );
    } on PlatformException {
      return AgeAssurance.unknown;
    } on MissingPluginException {
      return AgeAssurance.unknown;
    }
  }
}
