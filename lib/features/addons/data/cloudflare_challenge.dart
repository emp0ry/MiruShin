/// Detects Cloudflare anti-bot interstitials ("Just a moment..." / Turnstile) in
/// the responses the addon JS runtime gets back from Dio.
///
/// Cloudflare serves these as a `403`/`503` with a `Server: cloudflare` header
/// (or the newer `cf-mitigated: challenge` header) and an HTML body that wires
/// up the `cdn-cgi/challenge-platform` script. Plain HTTP clients can't pass the
/// challenge, so when one is detected the runtime hands off to an interactive
/// WebView that runs the challenge and captures the `cf_clearance` cookie.
class CloudflareChallenge {
  const CloudflareChallenge._();

  /// Status codes Cloudflare uses for managed challenges.
  static const Set<int> _challengeStatuses = <int>{403, 503};

  /// Substrings that only appear on a challenge/interstitial page.
  static const List<String> _bodyMarkers = <String>[
    'cdn-cgi/challenge-platform',
    '__cf_chl',
    'cf_chl_opt',
    'cf-browser-verification',
    'turnstile',
    'just a moment',
    'enable javascript and cookies to continue',
  ];

  /// Markers used by the interactive browser while an interstitial is live.
  /// This list is intentionally broader than [_bodyMarkers], because the
  /// browser probe already knows it is inspecting a challenge navigation.
  static const List<String> _documentMarkers = <String>[
    'cdn-cgi/challenge-platform',
    '__cf_chl',
    'cf_chl',
    'cf-browser-verification',
    'cf-turnstile',
    'turnstile',
    'just a moment',
    'verify you are human',
    'verifying you are human',
    'confirm you are human',
    'this may take a few seconds',
    'verification is taking longer',
    'please stand by',
    'checking your browser',
    'checking if the site connection is secure',
    'review the security of your connection',
    'needs to review the security',
    'enable javascript and cookies to continue',
    'cloudflare ray id',
    'performance & security by cloudflare',
  ];

  /// Whether [status] + [headers] + [body] look like a Cloudflare challenge
  /// (as opposed to a genuine 403/503 from the origin).
  ///
  /// [headers] keys are matched case-insensitively; values may be a `String` or
  /// a `List<String>` (Dio exposes both shapes).
  static bool isChallenge(
    int? status,
    Map<String, dynamic> headers,
    String body,
  ) {
    if (status == null || !_challengeStatuses.contains(status)) return false;

    final String mitigated = _header(headers, 'cf-mitigated').toLowerCase();
    if (mitigated.contains('challenge')) return true;

    final bool servedByCloudflare = _header(
      headers,
      'server',
    ).toLowerCase().contains('cloudflare');
    if (!servedByCloudflare) return false;

    final String haystack = body.toLowerCase();
    for (final String marker in _bodyMarkers) {
      if (haystack.contains(marker)) return true;
    }
    return false;
  }

  /// Whether the current browser document still looks like a Cloudflare
  /// interstitial. Keeping this classification pure lets the interactive
  /// solver use native title/navigation events before resorting to a DOM probe.
  /// Set [trustTitle] to false after a challenge was already observed so a
  /// stale WKWebView title cannot outweigh a clean live URL and document.
  /// [trustPassiveChallengeScript] is deliberately false by default: every
  /// browser engine can retain Cloudflare's background `jsd` script after the
  /// protected document has already loaded. Callers may opt in only when that
  /// script is known to belong to the active interstitial.
  static bool isChallengeDocument({
    String title = '',
    String url = '',
    String text = '',
    String html = '',
    bool hasSelector = false,
    bool isLoading = false,
    bool trustTitle = true,
    bool trustPassiveChallengeScript = false,
  }) {
    if (isLoading || hasSelector) return true;
    final String document = '$url\n$text\n$html'.toLowerCase();
    if (_documentMarkers.any(
      (String marker) =>
          (trustPassiveChallengeScript ||
              marker != 'cdn-cgi/challenge-platform') &&
          document.contains(marker),
    )) {
      return true;
    }

    // WKWebView can retain the interstitial's title briefly after Cloudflare
    // has replaced/navigated the document. Callers that already observed the
    // challenge can therefore ask us to classify the live URL/body without
    // letting that stale title keep the solver open forever.
    if (!trustTitle) return false;
    final String normalizedTitle = title.toLowerCase();
    return _documentMarkers.any(normalizedTitle.contains);
  }

  /// Whether structural DOM evidence still represents a blocking challenge.
  ///
  /// A normal site can retain a generic Turnstile widget after verification on
  /// WebView2 as well as WebKit. Strong visible interstitial nodes always block,
  /// while generic visible Turnstile nodes stop blocking after their token
  /// completes or the challenged document navigates.
  static bool hasBlockingChallengeSelector({
    required bool hasStrongSelector,
    required bool hasTurnstileSelector,
    required bool turnstileSolved,
    required bool navigatedAfterChallenge,
  }) {
    if (hasStrongSelector) return true;
    if (!hasTurnstileSelector) return false;
    return !turnstileSolved && !navigatedAfterChallenge;
  }

  static String _header(Map<String, dynamic> headers, String name) {
    final String target = name.toLowerCase();
    for (final MapEntry<String, dynamic> entry in headers.entries) {
      if (entry.key.toLowerCase() != target) continue;
      final dynamic value = entry.value;
      if (value is List) return value.join(', ');
      return value?.toString() ?? '';
    }
    return '';
  }
}
