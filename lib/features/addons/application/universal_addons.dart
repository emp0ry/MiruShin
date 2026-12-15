import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/security/app_secure_storage.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/public_addon.dart';
import '../data/addon_media_session.dart';
import '../data/addon_transport.dart';
import '../data/managed_torrent.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';

final addonProtocolProvider = Provider<AddonProtocol>((Ref ref) {
  return AddonProtocol(AddonTransport());
});

final universalAddonsProvider =
    AsyncNotifierProvider<UniversalAddons, List<NetworkAddon>>(
      UniversalAddons.new,
    );

// Ranking alone must never enable a source, contact a host or suppress fallback.
List<NetworkAddon> preferInstalledSource(
  List<NetworkAddon> sources,
  String? hint,
) {
  if (hint == null) return sources;
  final matches = sources
      .where((a) => a.enabled && a.sourceHint == hint)
      .toList();
  if (matches.length != 1 || identical(matches.single, sources.first)) {
    return sources;
  }
  return [
    matches.single,
    ...sources.where((a) => !identical(a, matches.single)),
  ];
}

class NetworkAddon {
  NetworkAddon({
    required this.key,
    required this.url,
    required this.rawManifest,
    required this.rawCapabilities,
    required this.allowLocal,
    this.enabled = true,
  }) : manifest = StremioManifest(rawManifest),
       capabilities = rawCapabilities == null
           ? null
           : MiruShinCapabilities(rawCapabilities);

  final String key;
  final Uri url;
  final AddonJson rawManifest;
  final AddonJson? rawCapabilities;
  final bool allowLocal;
  final bool enabled;
  final StremioManifest manifest;
  final MiruShinCapabilities? capabilities;

  AddonRating get rating {
    final label = capabilities?.rating ?? AddonRating.unknown;
    return manifest.adult && label.index < AddonRating.adult.index
        ? AddonRating.adult
        : label;
  }

  Uri get configureUrl => addonConfigureUri(url);

  bool permitsLocal(Uri target) => allowLocal && target.origin == url.origin;

  Uri mediaUrl(String value) {
    final Uri target = addonHttpUri(value);
    if (isLocalAddonHost(target.host) && !permitsLocal(target)) {
      throw const AddonException(
        'This media URL needs authorization for its local origin.',
      );
    }
    return target;
  }

  PublicAddon? publicCandidate(int index, {bool paths = false}) =>
      PublicAddon.candidate(
        url: url.toString(),
        installationKey: key,
        extended: capabilities != null,
        local: allowLocal,
        paths: paths,
        configurable:
            manifest.configurationRequired ||
            manifest.configurable ||
            rawManifest['config'] != null,
        rank: index,
        enabled: enabled,
      );

  String? get hintKey =>
      addonHintKey(rawManifest['id'], extended: capabilities != null);
  bool matchesHint(AddonHint item) =>
      !allowLocal &&
      !manifest.configurable &&
      !manifest.configurationRequired &&
      rawManifest['config'] == null &&
      hintKey == item.key &&
      canMatchAddonAddress(url.toString());

  String? get sourceHint => publicCandidate(0, paths: true)?.sourceHint;

  bool matchesPublic(PublicAddon item) =>
      publicCandidate(item.rank, paths: true)?.key == item.key &&
      url.toString() == item.url;

  NetworkAddon withEnabled(bool value) => copyAccess(enabled: value);

  NetworkAddon copyAccess({bool? enabled, bool? allowLocal}) => NetworkAddon(
    key: key,
    url: url,
    rawManifest: rawManifest,
    rawCapabilities: rawCapabilities,
    allowLocal: allowLocal ?? this.allowLocal,
    enabled: enabled ?? this.enabled,
  );

  factory NetworkAddon.fromJson(AddonJson json) {
    return NetworkAddon(
      key: json['key']! as String,
      url: addonManifestUri(json['url']! as String),
      rawManifest: json['manifest']! as AddonJson,
      rawCapabilities: json['capabilities'] as AddonJson?,
      allowLocal: json['allowLocal'] == true,
      enabled: json['enabled'] == true,
    );
  }

  AddonJson toJson() => {
    'key': key,
    'url': url.toString(),
    'manifest': rawManifest,
    'capabilities': rawCapabilities,
    'allowLocal': allowLocal,
    'enabled': enabled,
  };
}

final addonStorageProvider = Provider<AppSecureStorage>(
  (Ref ref) => const AppSecureStorage(),
);

final addonTorrentCompanionProvider = FutureProvider<TorrentCompanion?>((
  Ref ref,
) async {
  if (!torrentBuildIncluded || !addonMediaPlaybackAvailable) return null;
  try {
    final String? configured = await ref
        .watch(addonStorageProvider)
        .readAddonTorrentCompanion();
    return configured == null || configured.isEmpty
        ? null
        : TorrentCompanion(configured);
  } on Object {
    return null;
  }
});

final managedTorrentEngineProvider = Provider.autoDispose<ManagedTorrentEngine>(
  (ref) {
    final engine = ManagedTorrentEngine();
    ref.onDispose(() => unawaited(engine.close()));
    return engine;
  },
);

class UniversalAddons extends AsyncNotifier<List<NetworkAddon>> {
  Future<void> _writes = Future<void>.value();

  @override
  Future<List<NetworkAddon>> build() async {
    if (!addonTransportAvailable) return const [];
    try {
      final String? raw = await ref
          .watch(addonStorageProvider)
          .readAddonRegistry();
      if (raw == null) return const [];
      final AddonJson json = jsonDecode(raw) as AddonJson;
      if (json['version'] != 1 || json['addons'] is! List) {
        throw const FormatException();
      }
      return List.unmodifiable(
        (json['addons']! as List).map(
          (Object? entry) => NetworkAddon.fromJson(entry! as AddonJson),
        ),
      );
    } on Object {
      throw const AddonException(
        'Could not read the addon registry. Unlock secure storage and reopen MiruShin.',
      );
    }
  }

  Future<NetworkAddon> inspect(
    String input, {
    required bool allowLocal,
    required AddonCancellation cancellation,
  }) async {
    final Uri url = addonManifestUri(input);
    final AddonProtocol protocol = ref.read(addonProtocolProvider);
    final AddonJson manifest;
    try {
      manifest = await protocol.manifest(
        url,
        allowLocal,
        cancellation,
        refresh: true,
      );
    } on AddonException catch (error) {
      if (error.status == 400) {
        throw const AddonException(
          'The addon server rejected this manifest URL (HTTP 400). Copy a fresh install link from the addon configuration page.',
          status: 400,
        );
      }
      rethrow;
    }
    final StremioManifest standard = StremioManifest(manifest);
    AddonJson? capabilities;
    try {
      capabilities = await protocol.capabilities(
        url,
        allowLocal,
        cancellation,
        refresh: true,
      );
    } on AddonException {
      // Optional extension discovery must not make the base addon unavailable.
      cancellation.check();
    }
    return NetworkAddon(
      key: sha256
          .convert(utf8.encode('${url.origin}\u0000${standard.id}'))
          .toString(),
      url: url,
      rawManifest: {
        for (final String key in [
          'id',
          'name',
          'version',
          'description',
          'logo',
          'author',
          'types',
          'resources',
          'idPrefixes',
          'catalogs',
          'behaviorHints',
        ])
          if (manifest.containsKey(key)) key: manifest[key],
        if (manifest['config'] != null) 'config': true,
      },
      rawCapabilities: capabilities,
      allowLocal: allowLocal,
    );
  }

  // Called only after a fresh inspection and a separate install confirmation.
  Future<void> restorePublic(
    NetworkAddon addon,
    PublicAddon item,
    bool Function() stillApproved,
  ) => _change((current) {
    if (!stillApproved() ||
        !addon.matchesPublic(item) ||
        current.any((a) => a.key == addon.key || a.url == addon.url) ||
        current.length >= 50) {
      throw const AddonException('Could not install the addon.');
    }
    current.insert(
      item.rank.clamp(0, current.length),
      addon.withEnabled(item.enabled),
    );
    return current;
  });

  Future<void> restoreMatched(
    NetworkAddon addon,
    AddonHint hint,
    bool Function() approved,
  ) => _change((current) {
    if (!approved() ||
        !addon.matchesHint(hint) ||
        current.length >= 50 ||
        current.any(
          (a) =>
              a.url == addon.url ||
              a.key == addon.key ||
              a.manifest.id == addon.manifest.id,
        )) {
      throw const AddonException('Could not install the addon.');
    }
    current.insert(
      hint.rank.clamp(0, current.length),
      addon.withEnabled(hint.enabled),
    );
    return current;
  });

  Future<void> install(NetworkAddon addon, {bool? restoreEnabled}) {
    if (addon.manifest.configurationRequired) {
      throw const AddonException(
        'Configure this addon and use the install URL it provides.',
      );
    }
    return _change((List<NetworkAddon> current) {
      final int position = current.indexWhere(
        (NetworkAddon old) => old.key == addon.key,
      );
      if (position < 0) {
        if (current.length >= 50) {
          throw const AddonException(
            'Remove an addon before installing another.',
          );
        }
        return [...current, addon.withEnabled(restoreEnabled ?? addon.enabled)];
      }
      return current
        ..[position] = addon.withEnabled(
          restoreEnabled ?? current[position].enabled,
        );
    });
  }

  Future<void> refresh(
    NetworkAddon previous,
    AddonCancellation cancellation,
  ) async {
    final NetworkAddon updated = await inspect(
      previous.url.toString(),
      allowLocal: previous.allowLocal,
      cancellation: cancellation,
    );
    if (updated.key != previous.key) {
      throw const AddonException(
        'The addon changed its identity. Review the new addon before installing.',
      );
    }
    if (updated.manifest.configurationRequired) {
      throw const AddonException('The addon needs configuration again.');
    }
    await _change((List<NetworkAddon> entries) {
      cancellation.check();
      final int position = entries.indexWhere(
        (addon) => addon.key == previous.key,
      );
      if (position < 0) {
        throw const AddonException('This addon is no longer installed.');
      }
      final current = entries[position];
      // The enable switch keeps the inspected configuration and manifest data.
      // Installation and another successful refresh both replace that data.
      if (current.url != previous.url ||
          current.allowLocal != previous.allowLocal ||
          !identical(current.rawManifest, previous.rawManifest) ||
          !identical(current.rawCapabilities, previous.rawCapabilities)) {
        throw const AddonException(
          'The addon changed while checking for updates. Try again.',
        );
      }
      entries[position] = updated.withEnabled(current.enabled);
      return entries;
    });
    ref.read(addonProtocolProvider).transport.clearCache();
  }

  Future<void> setEnabled(String key, bool enabled) => _change(
    (List<NetworkAddon> current) => [
      for (final NetworkAddon addon in current)
        if (addon.key == key) addon.withEnabled(enabled) else addon,
    ],
  );

  Future<void> remove(String key) => _change(
    (List<NetworkAddon> current) =>
        current.where((addon) => addon.key != key).toList(),
  );

  Future<void> revokeLocalAccess(String key) async {
    await _change(
      (current) => [
        for (final addon in current)
          if (addon.key == key) addon.copyAccess(allowLocal: false) else addon,
      ],
    );
    ref.read(addonProtocolProvider).transport.clearCache();
  }

  Future<void> move(String key, int step) =>
      _change((List<NetworkAddon> current) {
        final int from = current.indexWhere((addon) => addon.key == key);
        final int to = from + step;
        if (from >= 0 && to >= 0 && to < current.length) {
          current.insert(to, current.removeAt(from));
        }
        return current;
      });

  Future<void> _change(List<NetworkAddon> Function(List<NetworkAddon>) update) {
    final Future<void> operation = _writes.then((_) async {
      final List<NetworkAddon> current = await future;
      final List<NetworkAddon> entries = List.unmodifiable(
        update(current.toList()),
      );
      try {
        await ref
            .read(addonStorageProvider)
            .writeAddonRegistry(
              jsonEncode({
                'version': 1,
                'addons': entries
                    .map((NetworkAddon addon) => addon.toJson())
                    .toList(),
              }),
            );
      } on Object {
        throw const AddonException(
          'Could not save addons. Unlock secure storage and try again.',
        );
      }
      state = AsyncData(entries);
      if (ref.mounted) ref.read(mirushinIdProvider)?.portableChanged();
    });
    _writes = operation.then((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }
}

class AddonLibrary {
  AddonLibrary(
    this.protocol,
    this.addon,
    this.cancellation, {
    this.policy = AddonContentPolicy.current,
  });

  final AddonProtocol protocol;
  final NetworkAddon addon;
  final AddonCancellation cancellation;

  final AddonContentPolicy policy;

  bool allows(List<AddonRating> ratings) =>
      policy.allowsTransport([addon.rating]) && policy.allows(ratings);

  Future<List<AddonMedia>> catalog(
    AddonCatalog catalog, {
    required bool extended,
    bool Function(AddonMedia)? matchesLibraryTitle,
    Map<String, String> extras = const {},
  }) async {
    if (catalog.extras.entries.any(
      (entry) => entry.value.required && (extras[entry.key]?.isEmpty ?? true),
    )) {
      throw const AddonException('Fill in the required catalog filters.');
    }
    final AddonJson json = await resource(
      'catalog',
      catalog.type,
      catalog.id,
      extras: extras,
      extended: extended,
    );
    if (json['metas'] is! List) {
      throw const AddonException('The addon returned an invalid catalog.');
    }
    final List<AddonMedia> items = [];
    for (final AddonJson entry in addonObjects(json['metas'])) {
      try {
        final AddonMedia media = AddonMedia(
          entry,
          expectedType: catalog.type,
          extended: extended,
        );
        if (allows([media.rating]) ||
            (media.rating == AddonRating.unknown &&
                matchesLibraryTitle?.call(media) == true)) {
          items.add(media);
        }
      } on AddonException {
        // One invalid preview must not discard the rest of the catalog.
      }
    }
    return items;
  }

  Future<AddonMedia> metadata(
    AddonMedia preview, {
    required bool extended,
    bool refresh = false,
    bool verifiedLibraryTitle = false,
  }) async {
    if (preview.rating != AddonRating.unknown && !allows([preview.rating])) {
      throw const AddonException(
        'This title is restricted by your edition’s content policy.',
      );
    }
    if (!extended &&
        !addon.manifest.supports('meta', preview.type, preview.id)) {
      if (verifiedLibraryTitle || allows([preview.rating])) return preview;
      throw const AddonException('Details unavailable');
    }
    final AddonJson response = await resource(
      'meta',
      preview.type,
      preview.id,
      extended: extended,
      refresh: refresh,
    );
    final Object? value = response['meta'];
    if (value is! AddonJson || value['id'] != preview.id) {
      throw const AddonException('The addon could not identify this title.');
    }
    final AddonMedia media = AddonMedia(
      value,
      expectedType: preview.type,
      extended: extended,
    );
    if ((!verifiedLibraryTitle && !allows([media.rating])) ||
        !policy.allowsTransport([addon.rating]) ||
        (media.rating != AddonRating.unknown && !allows([media.rating]))) {
      throw const AddonException(
        'This title is restricted by your edition’s content policy.',
      );
    }
    return media;
  }

  Future<AddonJson> resource(
    String name,
    String type,
    String id, {
    bool extended = false,
    Map<String, String> extras = const {},
    bool refresh = false,
  }) {
    if (!addon.enabled || !policy.allowsTransport([addon.rating])) {
      throw const AddonException('Enable this addon to use it.');
    }
    return protocol.resource(
      manifest: addon.url,
      name: name,
      type: type,
      id: id,
      allowLocal: addon.allowLocal,
      cancellation: cancellation,
      extras: extras,
      extended: extended,
      refresh: refresh,
    );
  }
}
