import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'mirushin_id_controller.dart';

/// Watch just the session and its age signals. A connectivity event says
/// nothing about age. The controller enforces session and snapshot expiry.
final contentAccountProvider = Provider((ref) {
  final account = ref.watch(mirushinIdProvider);
  snapshot() => (
    owner: account?.user?.id,
    loading: account?.initializing == true,
    eligible: account?.adultEligible == true,
    optedIn: account?.tmdbAdultOptIn == true,
    minor: account?.knownMinor == true,
  );
  final current = snapshot();
  if (account != null) {
    void changed() {
      if (snapshot() != current) ref.invalidateSelf();
    }

    account.addListener(changed);
    ref.onDispose(() => account.removeListener(changed));
  }
  return current;
});

final contentEligibilityProvider = Provider((ref) {
  final state = ref.watch(contentAccountProvider);
  return (
    adultEligible: state.eligible,
    tmdbAdultOptIn: state.eligible && state.optedIn,
  );
});

final mirushinKnownMinorProvider = Provider<bool>(
  (ref) => ref.watch(contentAccountProvider.select((s) => s.minor)),
);
