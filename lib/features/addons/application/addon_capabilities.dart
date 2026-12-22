import '../../../shared/models/media_item.dart';
import '../domain/legacy_js_models.dart';
import 'universal_addons.dart';

const addonVideoTypes = {'anime', 'movie', 'series'};
const addonComicTypes = {'manga', 'manhwa', 'manhua'};
bool isAddonVideoType(String type) =>
    addonVideoTypes.contains(type) || const {'tv', 'channel'}.contains(type);

enum AddonCapability {
  video('Video streaming'),
  reading('Reading'),
  catalog('Catalogs'),
  metadata('Metadata'),
  subtitles('Subtitles'),
  timing('Timing and Skip OP/ED');

  const AddonCapability(this.label);
  final String label;
}

extension NetworkAddonRouting on NetworkAddon {
  bool canStream(String type) =>
      enabled &&
      isAddonVideoType(type) &&
      manifest.typesFor('stream').contains(type);

  Set<String> get readingTypes => {
    if (capabilities?.versions['reader'] == 1)
      for (final type in {
        ...manifest.types,
        for (final catalog in capabilities!.catalogs) catalog.type,
      })
        if (addonComicTypes.contains(type)) type,
  };

  bool canRead(String type) => enabled && readingTypes.contains(type);

  Set<String> get supportedTypes => {
    for (final type in {
      ...manifest.types,
      for (final catalog in capabilities?.catalogs ?? const []) catalog.type,
    })
      if (isAddonVideoType(type) || addonComicTypes.contains(type)) type,
  };

  Set<AddonCapability> get supportedCapabilities => {
    if (manifest.typesFor('stream').any(isAddonVideoType))
      AddonCapability.video,
    if (readingTypes.isNotEmpty) AddonCapability.reading,
    if (manifest.catalogs.isNotEmpty ||
        capabilities?.catalogs.isNotEmpty == true)
      AddonCapability.catalog,
    if (manifest.typesFor('meta').isNotEmpty) AddonCapability.metadata,
    if (manifest.typesFor('subtitles').any(isAddonVideoType))
      AddonCapability.subtitles,
    if (capabilities?.versions['timing'] == 1) AddonCapability.timing,
  };
}

Set<String> legacyVideoTypes(LegacyJsAddonManifest manifest) => {
  for (final type in [MediaType.anime, MediaType.movie, MediaType.series])
    if (manifest.supportsMediaType(type)) type.name,
};

// Generic legacy video manifests (all, multi, or an omitted type) must
// never receive a manga search. Reading is an explicit capability.
Set<String> legacyReadingTypes(LegacyJsAddonManifest manifest) => {
  for (final token in manifest.type.toLowerCase().split(RegExp(r'[^a-z]+')))
    if (addonComicTypes.contains(token) || token == 'novel')
      token
    else if (token == 'comic')
      'manga',
};

bool isReadingMedia(MediaItem item) =>
    item.type == MediaType.manga ||
    item.externalIds['anilist_type']?.toUpperCase() == 'MANGA' ||
    RegExp(
      r'^(anilist|mal|shikimori):manga:',
      caseSensitive: false,
    ).hasMatch(item.id);

String addonMediaTypeLabel(String type) => switch (type) {
  'anime' => 'Anime',
  'series' || 'tv' || 'channel' => 'TV Series',
  'movie' => 'Movies',
  'manga' => 'Manga',
  'novel' => 'Novel',
  'manhwa' => 'Manhwa',
  'manhua' => 'Manhua',
  _ => type,
};
