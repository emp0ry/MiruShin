import '../../../core/content/content_safety_policy.dart';
import '../../../core/content/distribution_profile.dart';
import '../data/addon_transport.dart';
import 'addon_urls.dart';

String? addonText(Object? value, {int max = 512}) =>
    value is String && value.isNotEmpty && value.length <= max ? value : null;

List<AddonJson> addonObjects(Object? value) =>
    value is List ? value.whereType<AddonJson>().take(2000).toList() : const [];

List<String> _strings(Object? value) => value is List
    ? value.whereType<String>().where(safeAddonRouteValue).take(200).toList()
    : const [];

typedef AddonRating = ContentRating;

class AddonContentPolicy {
  const AddonContentPolicy({
    this.storeEdition = false,
    this.adultEligible = false,
    this.knownMinor = false,
    this.showMature = true,
    this.distribution = DistributionProfile.current,
  });

  factory AddonContentPolicy.fromPolicy(ContentSafetyPolicy policy) =>
      AddonContentPolicy(
        storeEdition: policy.storeEdition,
        adultEligible: policy.adultEligible,
        knownMinor: policy.knownMinor,
        showMature: policy.showMature,
        distribution: policy.distribution,
      );

  final bool storeEdition;
  final bool adultEligible;
  final bool knownMinor;
  final bool showMature;
  final DistributionProfile distribution;

  static const current = AddonContentPolicy();

  bool allows(Iterable<AddonRating> levels) => levels.every(
    ContentSafetyPolicy(
      storeEdition: storeEdition,
      adultEligible: adultEligible,
      knownMinor: knownMinor,
      showMature: showMature,
      distribution: distribution,
    ).allowsAddonClaim,
  );

  // Manifest and stream labels describe optional transport capabilities.
  // A catalog card or playback still requires eligible title metadata.
  bool allowsTransport(Iterable<AddonRating> labels) =>
      allows(labels.where((level) => level != AddonRating.unknown)) &&
      (!storeEdition || !labels.contains(AddonRating.unknown));

  static AddonRating rating(Object? value) => AddonRating.values.firstWhere(
    (AddonRating rating) => rating.name == value,
    orElse: () => AddonRating.unknown,
  );
}

class AddonCatalog {
  AddonCatalog(AddonJson json)
    : id = _requiredToken(json['id']),
      type = _requiredToken(json['type']),
      name = addonText(json['name']) ?? _requiredToken(json['id']),
      extras = {
        for (final AddonJson entry in addonObjects(json['extra']))
          if (addonText(entry['name']) case final String key
              when safeAddonRouteValue(key))
            key: CatalogExtra(
              entry['isRequired'] == true,
              _strings(entry['options']),
            ),
        for (final String name in _strings(json['extraSupported']))
          name: CatalogExtra(
            _strings(json['extraRequired']).contains(name),
            const [],
          ),
        for (final String name in _strings(json['extraRequired']))
          name: const CatalogExtra(true, []),
      };

  final String id;
  final String type;
  final String name;
  final Map<String, CatalogExtra> extras;
}

class CatalogExtra {
  const CatalogExtra(this.required, this.options);
  final bool required;
  final List<String> options;
}

String _requiredToken(Object? value) {
  if (value is String && safeAddonRouteValue(value)) return value;
  throw const AddonException(
    'The addon manifest contains an invalid identifier.',
  );
}

class StremioManifest {
  StremioManifest(AddonJson json)
    : id = _requiredToken(json['id']),
      name = _requiredToken(json['name']),
      version = _requiredToken(json['version']),
      description = addonText(json['description'], max: 8192) ?? '',
      catalogs = addonObjects(
        json['catalogs'],
      ).map(AddonCatalog.new).take(100).toList(),
      _types = _strings(json['types']),
      _prefixes = _strings(json['idPrefixes']),
      _resources = json['resources'] is List
          ? (json['resources']! as List).take(100).toList()
          : const [],
      _hints = json['behaviorHints'] is AddonJson
          ? json['behaviorHints']! as AddonJson
          : const {} {
    if (json['types'] is! List ||
        json['catalogs'] is! List ||
        !RegExp(
          r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$',
        ).hasMatch(version) ||
        (_resources.isEmpty && catalogs.isEmpty)) {
      throw const AddonException(
        'The server did not return a valid Stremio manifest.',
      );
    }
    for (final Object? resource in _resources) {
      if (resource is String) {
        _requiredToken(resource);
      } else if (resource is AddonJson) {
        _requiredToken(resource['name']);
        if (resource['types'] is! List) {
          throw const AddonException(
            'An addon resource is missing its supported types.',
          );
        }
      } else {
        throw const AddonException(
          'The addon manifest declares an invalid resource.',
        );
      }
    }
  }

  final String id;
  final String name;
  final String version;
  final String description;
  final List<AddonCatalog> catalogs;
  final List<String> _types;
  final List<String> _prefixes;
  final List<Object?> _resources;
  final AddonJson _hints;

  bool get configurationRequired => _hints['configurationRequired'] == true;
  bool get configurable =>
      configurationRequired || _hints['configurable'] == true;

  Set<String> get types => {
    ..._types,
    for (final catalog in catalogs) catalog.type,
  };

  Set<String> get resources => {
    if (catalogs.isNotEmpty) 'catalog',
    for (final Object? item in _resources)
      item is String ? item : (item as AddonJson)['name']! as String,
  };

  Set<String> typesFor(String resource) => {
    for (final Object? entry in _resources)
      if (entry is String && entry == resource)
        ..._types
      else if (entry is AddonJson && entry['name'] == resource)
        ..._strings(entry['types']),
  };

  bool supports(String resource, String type, String id) {
    if (resource == 'catalog') {
      return catalogs.any(
        (AddonCatalog catalog) => catalog.type == type && catalog.id == id,
      );
    }
    for (final Object? entry in _resources) {
      if (entry is String &&
          entry == resource &&
          _types.contains(type) &&
          (_prefixes.isEmpty || _prefixes.any(id.startsWith))) {
        return true;
      }
      if (entry is AddonJson &&
          entry['name'] == resource &&
          _strings(entry['types']).contains(type)) {
        final List<String> prefixes = _strings(entry['idPrefixes']);
        if (prefixes.isEmpty || prefixes.any(id.startsWith)) return true;
      }
    }
    return false;
  }
}

class MiruShinCapabilities {
  MiruShinCapabilities(AddonJson json)
    : versions = Map.unmodifiable({
        if (json['capabilities'] case final AddonJson capabilities)
          for (final MapEntry<String, Object?> capability
              in capabilities.entries)
            if (capability.value == 1) capability.key: 1,
      }),
      catalogs = addonObjects(
        json['catalogs'],
      ).map(AddonCatalog.new).take(100).toList(),
      rating = AddonContentPolicy.rating(json['classification']) {
    if (json['namespace'] != 'org.mirushin.addon' || json['version'] != 1) {
      throw const AddonException(
        'The addon uses an unsupported MiruShin Extended version.',
      );
    }
  }

  final Map<String, int> versions;
  final List<AddonCatalog> catalogs;
  final AddonRating rating;
}

class AddonProtocol {
  AddonProtocol(this.transport);

  final AddonTransport transport;

  Future<AddonJson> manifest(
    Uri url,
    bool allowLocal,
    AddonCancellation cancellation, {
    bool refresh = false,
  }) async {
    final AddonJson manifest = await transport.json(
      url,
      allowLocal: allowLocal,
      cancellation: cancellation,
      refresh: refresh,
    );
    StremioManifest(manifest);
    return manifest;
  }

  Future<AddonJson?> capabilities(
    Uri url,
    bool allowLocal,
    AddonCancellation cancellation, {
    bool refresh = false,
  }) async {
    try {
      final AddonJson json = await transport.json(
        addonEndpoint(url, 'mirushin/v1/capabilities.json'),
        allowLocal: allowLocal,
        cancellation: cancellation,
        refresh: refresh,
      );
      if (json['namespace'] != 'org.mirushin.addon' || json['version'] != 1) {
        return null;
      }
      MiruShinCapabilities(json);
      return json;
    } on AddonException catch (error) {
      if (error.status == 404 || error.status == 405 || error.status == 501) {
        return null;
      }
      rethrow;
    }
  }

  Future<AddonJson> resource({
    required Uri manifest,
    required String name,
    required String type,
    required String id,
    required bool allowLocal,
    required AddonCancellation cancellation,
    Map<String, String> extras = const {},
    bool extended = false,
    bool refresh = false,
  }) {
    final String extraPath = extras.isEmpty
        ? ''
        : '/${extras.entries.map((entry) => '${Uri.encodeComponent(entry.key)}=${Uri.encodeComponent(entry.value)}').join('&')}';
    final String prefix = extended ? 'mirushin/v1/' : '';
    final String path =
        '$prefix${addonRouteValue(name)}/${addonRouteValue(type)}/${addonRouteValue(id)}$extraPath.json';
    return transport.json(
      addonEndpoint(manifest, path),
      allowLocal: allowLocal,
      cancellation: cancellation,
      refresh: refresh,
    );
  }
}
