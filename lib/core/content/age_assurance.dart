enum AgeBand { unknown, under18, adult }

enum AgeAssuranceSource {
  none,
  selfDeclared,
  platformDeclared,
  platformConfirmed,
}

/// The app retains only a band and data provenance. It never treats a platform
/// age band as independent proof from an outside verifier or parental consent.
class AgeAssurance {
  const AgeAssurance(
    this.band,
    this.source, {
    this.verificationRequired = false,
  });

  static const unknown = AgeAssurance(AgeBand.unknown, AgeAssuranceSource.none);

  final AgeBand band;
  final AgeAssuranceSource source;
  final bool verificationRequired;
  bool get restrictsMature => band == AgeBand.under18 || verificationRequired;

  static AgeAssurance fromPlatform(Object? value) => switch (value) {
    'under18' => const AgeAssurance(
      AgeBand.under18,
      AgeAssuranceSource.platformDeclared,
    ),
    'adult-declared' => const AgeAssurance(
      AgeBand.adult,
      AgeAssuranceSource.platformDeclared,
    ),
    'adult-confirmed' => const AgeAssurance(
      AgeBand.adult,
      AgeAssuranceSource.platformConfirmed,
    ),
    'verification-required' => const AgeAssurance(
      AgeBand.unknown,
      AgeAssuranceSource.none,
      verificationRequired: true,
    ),
    _ => unknown,
  };
}
