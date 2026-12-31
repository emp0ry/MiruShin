import 'update_models.dart';

const iosSourceUrl = 'https://mirushin.emp0ry.com/source.json';
const iosBundleId = 'com.emp0ry.mirushin';
const _github = 'https://github.com/emp0ry/MiruShin/releases';
final _minimum = RegExp(r'^\d+\.\d+(?:\.\d+)?$');
final _label = RegExp(
  r'^MiruShin (\d+\.\d+\.\d+)\+([1-9]\d*) \(iOS (\d+\.\d+(?:\.\d+)?)\)$',
);

UpdateAsset? selectIosUpdateAsset(UpdateInfo info) {
  if (!info.hasUpdate ||
      info.iosProblem != null ||
      !stableTag.hasMatch(info.tagName)) {
    return null;
  }
  final tag = info.tagName;
  final name = 'MiruShin-ios-${info.marketingTag}.ipa';
  final ipa = info.assets
      .where((a) => a.name.toLowerCase().endsWith('.ipa'))
      .singleOrNull;
  if (ipa == null ||
      ipa.name != name ||
      !matchesReleaseAsset(ipa.downloadUrl, tag, name) ||
      ipa.size <= 0 ||
      ipa.size > 1024 * 1024 * 1024 ||
      ipa.sha256Digest == null) {
    return null;
  }
  return ipa;
}

/// New releases carry a label from the packaged Info.plist. A legacy source
/// entry is useful only when it identifies these exact GitHub bytes.
Future<UpdateInfo?> iosRelease({
  required Map<String, dynamic> release,
  required String current,
  required String os,
  required Future<dynamic> Function() readSource,
}) async {
  final tag = release['tag_name'];
  if (tag is! String ||
      !stableTag.hasMatch(tag) ||
      !stableTag.hasMatch('v$current') ||
      release['draft'] != false ||
      release['prerelease'] != false) {
    return null;
  }
  final version = tag.substring(1).split('+').first;
  final entries = (release['assets'] as List).whereType<Map>().where(
    (a) =>
        a['name'] is String &&
        (a['name'] as String).toLowerCase().endsWith('.ipa'),
  );
  final raw = entries.singleOrNull;
  final assets = <UpdateAsset>[
    if (raw != null && raw['state'] == 'uploaded' && raw['size'] is int)
      UpdateAsset(
        name: raw['name'] as String,
        downloadUrl: raw['browser_download_url'] as String,
        size: raw['size'] as int,
        digest: raw['digest'] as String?,
      ),
  ];
  int? build = releaseBuild(tag, release['name'] as String?);
  String? minimum;
  UpdateInfo result({bool newer = false, String? problem}) => UpdateInfo(
    tagName: tag,
    releaseUrl: '$_github/tag/$tag',
    hasUpdate: newer,
    assets: assets,
    releaseNotes: release['body'] as String? ?? '',
    buildNumber: build,
    iosMinimum: minimum,
    iosProblem: problem,
  );
  if (isNewerVersion(current, version)) return result();
  final asset = selectIosUpdateAsset(result(newer: true));
  if (asset == null) {
    return result(
      problem: 'No verified iOS package is available for this release.',
    );
  }
  final label = (raw!['label'] as String? ?? '').trim();
  if (label.isNotEmpty) {
    final match = _label.firstMatch(label);
    if (match == null ||
        match[1] != version ||
        int.tryParse(match[2]!) == null) {
      return result(problem: 'The iOS release metadata is invalid.');
    }
    if (build != null && build != int.parse(match[2]!)) {
      return result(problem: 'The iOS release metadata is invalid.');
    }
    build = int.parse(match[2]!);
    minimum = match[3];
  } else {
    try {
      final source = await readSource();
      final app = (source['apps'] as List)
          .whereType<Map>()
          .where((a) => a['bundleIdentifier'] == iosBundleId)
          .single;
      final entry = (app['versions'] as List)
          .whereType<Map>()
          .where(
            (v) =>
                v['version'] == version &&
                v['downloadURL'] == asset.downloadUrl &&
                v['size'] == asset.size &&
                v['sha256'] == asset.sha256Digest,
          )
          .single;
      final value = entry['minOSVersion'];
      if (value is String && _minimum.hasMatch(value)) minimum = value;
      final number = int.tryParse(entry['buildVersion']?.toString() ?? '');
      if (number != null && number > 0) {
        if (build != null && build != number) {
          return result(problem: 'The iOS release metadata is invalid.');
        }
        build = number;
      }
    } catch (_) {
      // A stale or unavailable feed cannot authorize a remote handoff.
    }
  }
  final target = build == null ? version : '$version+$build';
  if (!isNewerVersion(target, current)) {
    if (build != null && !current.contains('+')) {
      return result(problem: 'Could not determine the installed build.');
    }
    return result();
  }
  if (minimum != null && isNewerVersion(minimum, os)) {
    return result(problem: 'This update requires a newer iOS version.');
  }
  return result(newer: true);
}

enum IosMethod {
  automatic('Automatic'),
  trollStore('TrollStore'),
  trollStoreLite('TrollStore Lite'),
  appSync('AppSync Unified'),
  altStore('AltStore Classic'),
  sideStore('SideStore'),
  liveContainer('LiveContainer'),
  liveSideStore('LiveContainer + SideStore'),
  feather('Feather'),
  other('Other IPA installer'),
  manual('Manual installation');

  const IosMethod(this.label);
  final String label;
  bool get guest => this == liveContainer || this == liveSideStore;
  bool get troll => this == trollStore || this == trollStoreLite;

  String? scheme(Set<String> available) => switch (this) {
    trollStore || trollStoreLite => 'apple-magnifier',
    liveContainer || liveSideStore => 'livecontainer',
    sideStore => 'sidestore',
    altStore =>
      available.contains('altstore-classic') ? 'altstore-classic' : 'altstore',
    feather => 'feather',
    _ => null,
  };
}

class IosDetection {
  const IosDetection({
    required this.os,
    this.distributor = 'unknown',
    this.evidence = const {},
    this.available = const {},
  });
  final String os;
  final String distributor;
  final Set<String> evidence;
  final Set<String> available;

  bool get managed => const {
    'appStore',
    'testFlight',
    'marketplace',
    'web',
  }.contains(distributor);
  bool get guest =>
      evidence.contains('lcBundle') || evidence.contains('lcEnvironment');

  // The host may have been signed with SideStore. Updating that host would
  // leave the guest unchanged. Never infer a combined host from a handler.
  Set<IosMethod> get owners => guest
      ? {IosMethod.liveContainer}
      : {
          if (evidence.contains('trollStore')) IosMethod.trollStore,
          if (evidence.contains('trollStoreLite')) IosMethod.trollStoreLite,
          if (evidence.contains('sideStore')) IosMethod.sideStore,
          if (evidence.contains('altStore')) IosMethod.altStore,
        };

  IosMethod? get detected => owners.singleOrNull;

  // Full TrollStore and Apple's Magnifier share a handler. Do not send a
  // package to Magnifier on unsupported releases. Only the 16.7 RC supports
  // TrollStore, so require its marker there. Lite has its own requirements.
  bool get supportsTrollStore {
    if (!_minimum.hasMatch(os) || isNewerVersion('14.0', os)) return false;
    if (!isNewerVersion(os, '16.6.1')) return true;
    if (RegExp(r'^16\.7(?:\.0)?$').hasMatch(os)) {
      return evidence.contains('trollStore');
    }
    return RegExp(r'^17\.0(?:\.0)?$').hasMatch(os);
  }

  String get confidence {
    if (managed) return 'Confirmed';
    if (owners.length > 1) return 'Conflicting signals';
    if (detected == null) return 'Unknown';
    if (guest && !evidence.containsAll({'lcEnvironment', 'lcBundle'})) {
      return 'Probable';
    }
    if (detected == IosMethod.altStore && !evidence.contains('altIdentifier')) {
      return 'Probable';
    }
    return 'High';
  }
}

class IosUpdatePlan {
  const IosUpdatePlan(
    this.detection,
    this.method, {
    this.pending,
    this.confirmed,
  });
  final IosDetection detection;
  final IosMethod method;
  final String? pending;
  final String? confirmed;
  bool matches(IosUpdatePlan? other) =>
      other != null &&
      other.method == method &&
      other.detection.os == detection.os &&
      other.detection.distributor == detection.distributor &&
      other.detection.evidence.length == detection.evidence.length &&
      other.detection.evidence.containsAll(detection.evidence) &&
      other.detection.available.length == detection.available.length &&
      other.detection.available.containsAll(detection.available);
  IosMethod get effective => method == IosMethod.automatic
      ? detection.detected ?? IosMethod.manual
      : method;

  bool allows(IosMethod choice) =>
      !detection.managed &&
      (!detection.guest ||
          choice.guest ||
          choice == IosMethod.manual ||
          choice == IosMethod.automatic);

  bool get mismatch =>
      detection.owners.isNotEmpty &&
      !detection.owners.contains(effective) &&
      !(detection.guest && effective.guest);

  String? get handler {
    if (!allows(effective)) return null;
    if (effective == IosMethod.trollStore && !detection.supportsTrollStore) {
      return null;
    }
    final scheme = effective.scheme(detection.available);
    return detection.available.contains(scheme) ? scheme : null;
  }

  Uri? handoff(UpdateInfo info, {bool source = false}) {
    final asset = selectIosUpdateAsset(info);
    final scheme = handler;
    if (asset == null ||
        scheme == null ||
        info.iosMinimum == null ||
        !_minimum.hasMatch(detection.os) ||
        isNewerVersion(info.iosMinimum!, detection.os) ||
        (source && effective.troll)) {
      return null;
    }
    final url = source ? iosSourceUrl : asset.downloadUrl;
    final action = source ? 'source' : 'install';
    if (effective == IosMethod.feather) {
      return Uri.parse('feather://$action/$url');
    }
    return Uri(scheme: scheme, host: action, queryParameters: {'url': url});
  }
}
