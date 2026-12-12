import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/content/content_safety_policy.dart';
import '../../../core/content/distribution_profile.dart';
import 'mirushin_id_controller.dart';

final contentConnectionProvider = StreamProvider<bool>((ref) async* {
  final connectivity = Connectivity();
  bool connected(List<ConnectivityResult> values) =>
      values.any((value) => value != ConnectivityResult.none);
  yield connected(await connectivity.checkConnectivity());
  yield* connectivity.onConnectivityChanged.map(connected).distinct();
});

final contentEligibilityProvider = Provider((ref) {
  final account = ref.watch(mirushinIdProvider);
  (bool, bool, bool) eligibility() => (
    account?.adultEligible == true,
    account?.tmdbAdultOptIn == true,
    account?.knownMinor == true,
  );
  final current = eligibility();
  if (account != null) {
    void changed() {
      if (eligibility() != current) ref.invalidateSelf();
    }

    account.addListener(changed);
    ref.onDispose(() => account.removeListener(changed));
  }
  final eligible =
      !ContentSafetyPolicy.current.storeEdition &&
      DistributionProfile.current.allowsNeutralAdultMetadata &&
      current.$1 &&
      ref.watch(contentConnectionProvider).asData?.value == true;
  return (adultEligible: eligible, tmdbAdultOptIn: eligible && current.$2);
});

final mirushinKnownMinorProvider = Provider<bool>((ref) {
  final account = ref.watch(mirushinIdProvider);
  if (account == null) return false;
  final knownMinor = account.knownMinor;
  void changed() {
    if (account.knownMinor != knownMinor) ref.invalidateSelf();
  }

  account.addListener(changed);
  ref.onDispose(() => account.removeListener(changed));
  return knownMinor;
});
