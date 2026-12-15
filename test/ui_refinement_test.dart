import 'dart:ui' show Tristate;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/core/widgets/expandable_description.dart';
import 'package:mirushin/core/widgets/poster_image.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';

void main() {
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  test('Web Retina tiles use CDN previews, leaving opaque URLs untouched', () {
    const cover =
        'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/title.jpg';
    String tile(String url, {bool web = true}) =>
        posterForDisplay(url, 160, 240, 3, BoxFit.cover, web: web);
    expect(tile(cover), cover.replaceFirst('large', 'medium'));
    expect(tile(cover, web: false), cover);
    expect(tile('$cover?signature=opaque'), '$cover?signature=opaque');
    expect(
      tile('https://image.tmdb.org/t/p/original/cover.jpg'),
      'https://image.tmdb.org/t/p/w342/cover.jpg',
    );
    expect(
      posterForDisplay(cover, 440, 660, 2, BoxFit.cover, web: true),
      cover,
    );
  });

  test(
    'portrait cover decoding retains enough vertical pixels at Retina DPR',
    () {
      // 160 × 240 logical at 2×. A width-only decode would yield 320 × 445
      // for this image, forcing the cover fit to upscale it to 480 pixels tall.
      expect(posterDecodeSize(460, 640, 320, 480, BoxFit.cover).width, 345);
      expect(posterDecodeSize(460, 640, 320, 480, BoxFit.contain).width, 320);
      expect(posterDecodeSize(230, 320, 320, 480, BoxFit.cover).width, 230);
      expect(posterDecodeSize(1200, 600, 240, 360, BoxFit.cover).width, 720);
    },
  );

  test(
    'known CDN variants upgrade legacy URLs without affecting signed or unknown URLs',
    () {
      const legacy =
          'https://s4.anilist.co/file/anilistcdn/media/anime/cover/medium/bx1-GCsPm7waJ4kS.png';
      expect(
        posterCdnVariant(legacy, 320),
        legacy.replaceFirst('/medium/', '/large/'),
      );
      expect(
        posterCdnVariant(legacy, 76),
        legacy.replaceFirst('/medium/', '/small/'),
      );
      expect(
        posterCdnVariant('$legacy?token=example', 600),
        '$legacy?token=example',
      );
      expect(
        posterCdnVariant('https://image.tmdb.org/t/p/w500/cover.png', 540),
        'https://image.tmdb.org/t/p/w780/cover.png',
      );
      expect(
        posterCdnVariant('https://other.example/t/p/w500/cover.png', 540),
        'https://other.example/t/p/w500/cover.png',
      );
    },
  );

  test(
    'AniList statistics retain numeric scores and episode ranges from the API',
    () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              handler.resolve(
                Response<Map<String, Object?>>(
                  requestOptions: options,
                  data: {
                    'data': {
                      'User': {
                        'id': 1,
                        'mediaListOptions': {'scoreFormat': 'POINT_100'},
                        'statistics': {
                          'anime': {
                            'count': 15,
                            'scores': [
                              {'score': 85, 'count': 4},
                            ],
                            'lengths': [
                              {'length': '13-24', 'count': 13},
                            ],
                          },
                        },
                      },
                    },
                  },
                ),
              );
            },
          ),
        );
      final profile = await AniListApiClient(
        dio: dio,
        accessToken: 'fixture',
      ).fetchUserProfile(userId: 1);
      expect(profile.scoreFormat, 'POINT_100');
      expect(profile.animeStats.count, 15);
      expect(profile.animeStats.scores.single.label, '85');
      expect(profile.animeStats.scores.single.value, 85);
      expect(profile.animeStats.scores.single.count, 4);
      expect(profile.animeStats.lengths.single.label, '13-24');
    },
  );

  testWidgets(
    'compact switch supports keyboard toggling and a disabled state',
    (tester) async {
      final semantics = tester.ensureSemantics();
      var value = false;
      Widget app({bool enabled = true}) => MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => CompactSwitch(
              value: value,
              semanticLabel: 'Compact mode',
              onChanged: enabled
                  ? (next) => setState(() => value = next)
                  : null,
            ),
          ),
        ),
      );
      await tester.pumpWidget(app());
      final target = find.byType(CompactSwitch);
      expect(tester.getSize(target), const Size(48, 48));
      expect(
        tester.getSize(find.byKey(CompactSwitch.trackKey)),
        const Size(38, 22),
      );
      expect(
        tester.getSemantics(target).flagsCollection.isToggled,
        isNot(Tristate.none),
      );
      expect(
        tester.getSemantics(target).flagsCollection.isToggled,
        Tristate.isFalse,
      );
      final ink = tester.widget<InkWell>(
        find.descendant(of: target, matching: find.byType(InkWell)),
      );
      expect(ink.hoverColor, Colors.transparent);
      expect(ink.highlightColor, Colors.transparent);
      expect(ink.splashFactory, NoSplash.splashFactory);
      final press = await tester.startGesture(tester.getCenter(target));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      final track = find.descendant(
        of: target,
        matching: find.byType(AnimatedScale),
      );
      expect(tester.widget<AnimatedScale>(track).scale, .94);
      await press.cancel();
      await tester.pumpAndSettle();
      expect(value, false);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(value, true);
      expect(
        tester.getSemantics(target).flagsCollection.isToggled,
        Tristate.isTrue,
      );
      await tester.pumpWidget(app(enabled: false));
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(value, true);
      expect(
        tester.getSemantics(target).flagsCollection.isEnabled,
        Tristate.isFalse,
      );
      semantics.dispose();
    },
  );

  testWidgets(
    'description expands only on overflow and resets when text changes',
    (tester) async {
      Widget page(String description) => MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 360,
              child: ExpandableDescription(text: description),
            ),
          ),
        ),
      );
      final long = List.filled(
        10,
        'A paragraph with a clear ending.',
      ).join('\n\n');
      final other = List.filled(12, 'A new paragraph.').join('\n');
      await tester.pumpWidget(page('Short overview.'));
      await tester.pumpAndSettle();
      expect(find.text('Short overview.'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
      await tester.pumpWidget(page(long));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();
      expect(find.text('Show less'), findsOneWidget);
      await tester.pumpWidget(page(other));
      await tester.pumpAndSettle();
      expect(find.text('Show more'), findsOneWidget);
    },
  );
}
