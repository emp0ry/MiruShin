import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/addons/application/addon_playback.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/presentation/stream_ready_sheet.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/torrent_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  test('preserves long notes, removes locators and unsafe controls', () {
    final stream = AddonStream({
      'name': 'Demo',
      'description':
          '${'A ' * 275}\r\n第二行\u202e\nhttps://fixture.invalid/private\nmagnet:?xt=secret\nToken: hidden\nEN',
      'title': 'Dub',
    });
    expect(stream.description, endsWith('第二行\nEN'));
    expect(stream.label, contains('Dub'));
    expect(
      stream.label,
      isNot(contains(RegExp('hidden|secret|private|\u202e'))),
    );
  });
  for (final width in [370, 820]) {
    testWidgets('independent protected variants at $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final addon = NetworkAddon(
        rawCapabilities: null,
        key: 'fixture',
        url: Uri.parse('https://fixture.invalid/manifest.json'),
        rawManifest: {
          'name': 'Torrentio',
          'id': 'test.qa',
          'version': '1.0.0',
          'resources': ['stream'],
          'types': ['movie'],
          'catalogs': [],
        },
        allowLocal: false,
      );
      final raw = [
        for (final quality in ['1080p', '720p', '480p', '480p', '360p'])
          <String, Object?>{
            'name': 'Torrentio',
            'description':
                'Big Buck Bunny · $quality\nEnglish / Русский\nhttps://fixture.invalid/private',
            'title': 'Blender · Stereo',
            'infoHash': 'a' * 40,
            'fileIdx': quality == '1080p' ? 1 : 2,
            'behaviorHints': {
              'filename': 'folder/Bunny.$quality.mp4',
              'videoSize': quality == '1080p' ? '270532608' : 134217728,
            },
            'codec': 'AVC',
            'seeders': 8,
            'subtitles': [
              {
                'id': 'cc',
                'lang': 'en',
                'url': 'https://fixture.invalid/cc.srt',
              },
            ],
          },
      ];
      final media = AddonMedia({
        'id': 'qa:1',
        'type': 'movie',
        'name': 'Big Buck Bunny',
        'classification': 'general',
      }, expectedType: 'movie');
      final result =
          await AddonPlayback(
            AddonProtocol(AddonTransport()),
            [addon],
            AddonCancellation(),
            torrentCompanion: TorrentCompanion(
              'http://127.0.0.1:9988/abcdefghijklmnopqrstuvwx/',
            ),
          ).resolve(
            addon,
            media,
            AddonEpisode('qa:1', 'Movie', 1, 1, {'streams': raw}),
          );
      final item = result.item!;
      await tester.pumpWidget(
        MaterialApp(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  final selected = await chooseAddonStream(context, item);
                  expect(selected!.servers.first, same(item.servers[1]));
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(item.servers.map((v) => v.id).toSet(), hasLength(5));
      expect(find.textContaining('Bunny.1080p.mp4'), findsOneWidget);
      expect(find.textContaining('AVC · 258.0 MiB'), findsOneWidget);
      expect(find.textContaining('CC ×1  en'), findsWidgets);
      expect(find.textContaining('Reported seeds: 8 · #2'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect(find.textContaining('folder/'), findsNothing);
      await tester.tap(find.text('Big Buck Bunny · 720p'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
