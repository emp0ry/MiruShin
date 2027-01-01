import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/data/download_store.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/shared/models/media_item.dart';

final _addon = NetworkAddon(
  key: 'fixture',
  url: Uri.parse('https://reader.invalid/manifest.json'),
  rawManifest: {
    'id': 'fixture',
    'name': 'Reader',
    'version': '1.0.0',
    'resources': ['meta'],
    'types': ['manga'],
    'catalogs': [],
  },
  rawCapabilities: {
    'namespace': 'org.mirushin.addon',
    'version': 1,
    'capabilities': {'reader': 1},
  },
  allowLocal: false,
);

const _metadata = {
  'id': 'book',
  'name': 'Sample',
  'type': 'manga',
  'classification': 'general',
  'externalIds': {'anilist': '18'},
};
final _title = AddonMedia(_metadata, expectedType: 'manga', extended: true);

AddonChapterDownload _chapter(
  int ordinal, {
  String? id,
  num? number,
  int? tracker,
  bool? allowed = true,
}) => (
  chapterId: id ?? 'c$ordinal',
  chapterTitle: 'Part $ordinal',
  ordinal: ordinal,
  sourceNumber: number,
  trackerChapter: tracker,
  sourceAllowsDownload: allowed,
);

class _Addons extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [_addon];
}

class _NoAddons extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [];
}

class _Store extends DownloadStore {
  final writes = <List<DownloadedEpisode>>[];

  @override
  Future<String> rootPath() async => '/fixture';
  @override
  Future<List<DownloadedEpisode>> load() async => [];
  @override
  Future<void> save(List<DownloadedEpisode> episodes) async {
    writes.add(episodes);
  }
}

class _DiskStore extends DownloadStore {
  _DiskStore(this.directory);
  final Directory directory;
  final finished = Completer<void>();

  @override
  Future<Directory> root() async => directory;

  @override
  Future<void> save(List<DownloadedEpisode> episodes) async {
    await super.save(episodes);
    if (!finished.isCompleted &&
        episodes.every(
          (e) => e.isComplete || e.status == DownloadStatus.failed,
        )) {
      finished.complete();
    }
  }
}

void main() {
  late _Store store;
  late DownloadController queue;
  late List<String> requests;

  // By default the source revokes its offer between selection and processing.
  DownloadController controller(DownloadStore storage, {bool offer = false}) {
    final transport = AddonTransport(
      fetch:
          (
            uri, {
            required allowLocal,
            required cancellation,
            required maxBytes,
            required accept,
          }) async {
            if (offer && uri.path.endsWith('.png')) {
              return AddonPayload(
                Uint8List.fromList(utf8.encode(uri.path)),
                contentType: 'image/png',
              );
            }
            final resource = uri.pathSegments[2];
            final key = uri.pathSegments.last.split('.').first;
            requests.add(resource);
            final response = switch (resource) {
              'meta' => {'meta': _metadata},
              'chapters' => {
                'chapters': [
                  for (final id in ['c2', 'c7'])
                    {
                      'id': id,
                      'downloadAllowed': offer,
                      'classification': id == 'c7' ? 'mature' : 'general',
                      'number': id == 'c2' ? 2 : 7,
                      'volume': '2',
                      'language': 'RU',
                      'translation': 'Team',
                    },
                ],
              },
              'pages' when offer => {
                'chapterId': key,
                'classification': key == 'c2' ? 'teen' : 'general',
                'pages': [
                  for (final page in [1, 2])
                    {'url': 'https://reader.invalid/$key/$page.png'},
                ],
              },
              _ => throw StateError('Unexpected resource: $resource'),
            };
            return AddonPayload(
              Uint8List.fromList(utf8.encode(jsonEncode(response))),
            );
          },
    );
    addTearDown(transport.close);
    final container = ProviderContainer(
      overrides: [
        downloadStoreProvider.overrideWithValue(storage),
        universalAddonsProvider.overrideWith(_Addons.new),
        addonProtocolProvider.overrideWithValue(AddonProtocol(transport)),
        metadataContentPolicyProvider.overrideWithValue(
          ContentSafetyPolicy.current,
        ),
      ],
    );
    addTearDown(container.dispose);
    return container.read(downloadsProvider.notifier);
  }

  setUp(() {
    store = _Store();
    requests = [];
    queue = controller(store);
  });

  test(
    'empty, disabled and restricted selections leave the queue untouched',
    () async {
      expect(
        await queue.enqueueAddonChapters(
          addon: _addon,
          title: _title,
          chapters: [],
        ),
        0,
      );
      expect(
        await queue.enqueueAddonChapters(
          addon: _addon.withEnabled(false),
          title: _title,
          chapters: [_chapter(2)],
        ),
        0,
      );
      expect(
        await queue.enqueueAddonChapters(
          addon: _addon,
          title: _title,
          chapters: [
            _chapter(2, allowed: false),
            _chapter(7, id: 'https://reader.invalid/c7'),
          ],
        ),
        0,
      );
      expect(store.writes, isEmpty);
      expect(requests, isEmpty);
    },
  );

  if (!offlineDownloadsAvailable ||
      !DistributionProfile.current.allowsAddonDownloads) {
    test(
      'the distribution disallows chapter downloads even with permission',
      () async {
        expect(
          await queue.enqueueAddonChapters(
            addon: _addon,
            title: _title,
            chapters: [_chapter(2)],
          ),
          0,
        );
        expect(store.writes, isEmpty);
      },
    );
    return;
  }

  test('both chapters can be reopened from disk without the source', () async {
    final root = await Directory.systemTemp.createTemp('mirushin-chapters-');
    addTearDown(() => root.delete(recursive: true));
    final disk = _DiskStore(root);
    final online = controller(disk, offer: true);
    expect(
      await online.enqueueAddonChapters(
        addon: _addon,
        title: _title,
        chapters: [_chapter(2), _chapter(7)],
      ),
      2,
    );
    await disk.finished.future.timeout(const Duration(seconds: 5));
    await online.prepareForExit();

    final offline = ProviderContainer(
      overrides: [
        downloadStoreProvider.overrideWithValue(_DiskStore(root)),
        universalAddonsProvider.overrideWith(_NoAddons.new),
      ],
    );
    addTearDown(offline.dispose);
    final reader = offline.read(downloadsProvider.notifier);
    await reader.ensureLoaded();
    final saved = offline.read(downloadsProvider);
    expect(saved.map((e) => e.episodeNumber), [2, 7]);
    const stricter = ContentSafetyPolicy(showMature: false);
    expect(
      saved.first.media.externalIds['addon_source_ratings'],
      contains('teen'),
    );
    expect(saved.map((e) => stricter.allowsRecordedSource(e.media)), [
      true,
      false,
    ]);
    for (final entry in saved) {
      expect(entry.status, DownloadStatus.completed, reason: entry.error);
      expect(entry.episodeData['portableChapter'], entry.episodeNumber);
      expect(entry.episodeData['networkLanguage'], 'ru');
      expect(entry.episodeData['networkTranslation'], 'Team');
      expect(entry.episodeData['networkVolume'], 2);
      final chapter = await reader.chapterForReading(entry);
      final id = entry.episodeData['networkChapter'];
      for (final page in [1, 2]) {
        expect(
          await chapter!.readPage(page - 1),
          utf8.encode('/$id/$page.png'),
        );
      }
    }
  });

  test(
    'one registry write queues all eligible chapters in selection order',
    () async {
      final libraryManga = MediaItem.fromJson({
        'id': 'anilist:manga:18',
        'type': 'manga',
        'title': 'Library title',
        'externalIds': {
          'anilist': '18',
          'anilist_type': 'MANGA',
          'anilist_is_adult': 'false',
        },
      });
      final added = await queue.enqueueAddonChapters(
        addon: _addon,
        title: _title,
        libraryManga: libraryManga,
        chapters: [
          _chapter(7, number: 6.5),
          _chapter(8, allowed: false),
          _chapter(9, id: ''),
          _chapter(2, number: 2, tracker: 2),
          _chapter(10, id: 'c7', tracker: 10),
        ],
      );
      expect(added, 2);
      final queued = store.writes.first;
      expect(
        queued.map((row) => row.status),
        everyElement(DownloadStatus.queued),
      );
      expect(queued.map((row) => row.episodeNumber), [7, 2]);
      expect(queued.map((row) => row.episodeTitle), ['Part 7', 'Part 2']);
      expect(queued.map((row) => row.kind), everyElement(DownloadKind.manga));
      expect(queued.map((row) => row.mediaId), everyElement(libraryManga.id));
      expect(queued.map((row) => row.addonId), everyElement('network:fixture'));
      expect(queued.map((row) => row.relDir).toSet(), hasLength(2));
      expect(queued.first.episodeData, {
        'networkChapter': 'c7',
        'networkType': 'manga',
        'networkTitle': 'book',
        'networkNumber': 6.5,
      });
      expect(queued.last.episodeData['trackerChapter'], 2);
      await pumpEventQueue();
      expect(store.writes[1].map((row) => row.status), [
        DownloadStatus.downloading,
        DownloadStatus.queued,
      ]);
      expect(requests, ['meta', 'chapters', 'meta', 'chapters']);
      expect(
        store.writes.last.map((row) => row.status),
        everyElement(DownloadStatus.failed),
      );
    },
  );

  test(
    'single and batch downloads share IDs and do not infer tracker progress',
    () async {
      expect(
        await queue.enqueueAddonChapter(
          addon: _addon,
          title: _title,
          chapterId: 'c2',
          chapterTitle: 'Part 2',
          ordinal: 2,
          sourceAllowsDownload: true,
        ),
        isTrue,
      );
      await pumpEventQueue();
      final previous = store.writes.last.single;
      final added = await queue.enqueueAddonChapters(
        addon: _addon,
        title: _title,
        libraryManga: MediaItem.fromJson({
          'id': 'anilist:manga:88',
          'type': 'manga',
          'externalIds': {'anilist': '88'},
        }),
        chapters: [
          _chapter(3, id: 'c2'),
          _chapter(7, tracker: 7, number: double.nan),
        ],
      );
      expect(added, 1);
      await pumpEventQueue();
      final rows = store.writes.last;
      expect(rows.first, same(previous));
      expect(rows.last.mediaId, startsWith('addon:'));
      expect(rows.last.episodeData, isNot(contains('trackerChapter')));
      expect(rows.last.episodeData, isNot(contains('networkNumber')));
      final writeCount = store.writes.length;
      expect(
        await queue.enqueueAddonChapters(
          addon: _addon,
          title: _title,
          chapters: [_chapter(2), _chapter(7)],
        ),
        0,
      );
      expect(store.writes, hasLength(writeCount));
    },
  );
}
