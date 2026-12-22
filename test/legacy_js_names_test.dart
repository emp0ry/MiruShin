import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/mirushin_id/data/sealed_connections.dart';

void main() {
  test('stored and shared names keep the spelling used by older versions', () {
    expect(
      [
        LegacyJsNames.addonFolder,
        LegacyJsNames.webFilePrefix,
        LegacyJsNames.webFilesDatabase,
        LegacyJsNames.connectionSlot,
        LegacyJsNames.workerUrlKey,
        LegacyJsNames.moduleSourcesKey,
        LegacyJsNames.sourceLanguagesKey,
        LegacyJsNames.watchedEpisodesKey,
        LegacyJsNames.readerCheckpointPrefix,
        LegacyJsNames.exportFormat,
        LegacyJsNames.backupFiles,
        LegacyJsNames.workerUrlField,
        LegacyJsNames.connectionGroup,
        LegacyJsNames.readerType,
        LegacyJsNames.readerIdentity,
        LegacyJsNames.mediaPrefix,
        LegacyJsNames.addonSlug,
        LegacyJsNames.itemPrefix,
        LegacyJsNames.addonId,
        LegacyJsNames.episodeHref,
        LegacyJsNames.sourceId,
        LegacyJsNames.seasonNumber,
        LegacyJsNames.seasonName,
        LegacyJsNames.seasonOriginalName,
        LegacyJsNames.seasonFullTitle,
        LegacyJsNames.seasonAliases,
        LegacyJsNames.partyAddonId,
        LegacyJsNames.partyAddonFingerprint,
        LegacyJsNames.partyEpisodeHref,
        LegacyJsNames.pairingFileTitle,
      ],
      [
        'sora_addons',
        'mirushin.web_file.mirushin_web/sora_addons/',
        'mirushin.sora.files',
        'mirushin.sora.connection.v1',
        'settings.soraWebProxyUrl',
        'sora.moduleSources',
        'sora.sourceLanguages',
        'sora.watchedEpisodes',
        'sora.reader.v1.',
        'mirushin.sora.addons.v1',
        'soraAddons',
        'soraWebProxyUrl',
        'sora',
        'sora-reader',
        'sora',
        'sora:',
        'sora-addon',
        'sora_',
        'sora_addon_id',
        'sora_episode_href',
        'sora_source_id',
        'sora_season_number',
        'sora_season_name',
        'sora_season_original_name',
        'sora_season_full_title',
        'sora_season_aliases',
        'soraAddonId',
        'soraAddonFingerprint',
        'soraEpisodeHref',
        'sora web',
      ],
    );
  });

  test('every connection group keeps its stored name', () {
    expect(ConnectionGroup.legacyWeb.storedName, 'sora');
    for (final group in ConnectionGroup.values) {
      expect(ConnectionGroup.fromStoredName(group.storedName), group);
      if (group != ConnectionGroup.legacyWeb) {
        expect(group.storedName, group.name);
      }
    }
  });

  test('an encrypted copy stays readable by earlier app versions', () async {
    final key = SealedConnections.generateKey();
    const connection = {'origin': 'https://legacy.example', 'key': 'dummy'};
    final sealed = await SealedConnections.seal(key, 'alpha', 1, {
      ConnectionGroup.legacyWeb: connection,
    });
    final box = SecretBox.fromConcatenation(
      base64Url.decode(base64Url.normalize(sealed.substring(3))),
      nonceLength: 12,
      macLength: 16,
    );
    final plain = await AesGcm.with256bits().decrypt(
      box,
      secretKey: SecretKey(
        base64Url.decode(base64Url.normalize(key.substring(4))),
      ),
      aad: utf8.encode('mirushin/connections/v1/alpha/1'),
    );
    expect(jsonDecode(utf8.decode(plain)), {'sora': connection});
    expect(await SealedConnections.open(key, 'alpha', 1, sealed), {
      ConnectionGroup.legacyWeb: connection,
    });
  });
}
