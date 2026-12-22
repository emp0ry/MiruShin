/// Names that are already stored on devices, in backups and synced copies,
/// sent between app versions, or used by deployed personal Workers.
///
/// The feature is called Legacy JS everywhere else. These values must never
/// change: a new spelling would lose installed addons, reading positions,
/// downloads and Worker connections.
abstract final class LegacyJsNames {
  // Files and records on the device.
  static const addonFolder = 'sora_addons';
  static const webFilePrefix = 'mirushin.web_file.mirushin_web/$addonFolder/';
  static const webFilesDatabase = 'mirushin.sora.files';
  static const connectionSlot = 'mirushin.sora.connection.v1';

  // Preferences.
  static const workerUrlKey = 'settings.soraWebProxyUrl';
  static const moduleSourcesKey = 'sora.moduleSources';
  static const sourceLanguagesKey = 'sora.sourceLanguages';
  static const watchedEpisodesKey = 'sora.watchedEpisodes';
  static const readerCheckpointPrefix = 'sora.reader.v1.';

  // Backups, exports and synced copies.
  static const exportFormat = 'mirushin.sora.addons.v1';
  static const backupFiles = 'soraAddons';
  static const workerUrlField = 'soraWebProxyUrl';
  static const connectionGroup = 'sora';

  // Identifiers of titles, chapters and addons.
  static const readerType = 'sora-reader';
  static const readerIdentity = 'sora';
  static const mediaPrefix = 'sora:';
  static const addonSlug = 'sora-addon';
  static const itemPrefix = 'sora_';
  static const addonId = 'sora_addon_id';
  static const episodeHref = 'sora_episode_href';
  static const sourceId = 'sora_source_id';
  static const seasonNumber = 'sora_season_number';
  static const seasonName = 'sora_season_name';
  static const seasonOriginalName = 'sora_season_original_name';
  static const seasonFullTitle = 'sora_season_full_title';
  static const seasonAliases = 'sora_season_aliases';

  // Watch with Friends messages between app versions.
  static const partyAddonId = 'soraAddonId';
  static const partyAddonFingerprint = 'soraAddonFingerprint';
  static const partyEpisodeHref = 'soraEpisodeHref';

  // The first line of pairing files saved by earlier versions.
  static const pairingFileTitle = 'sora web';
}
