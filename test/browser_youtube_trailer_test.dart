@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/data/youtube_trailer_resolver.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/player/engine/player_engine_factory.dart';
import 'package:mirushin/features/player/engine/video_player_engine.dart';
import 'package:mirushin/features/player/engine/youtube_embed_player_engine_web.dart';
import 'package:mirushin/features/player/presentation/widgets/player_video_surface.dart';
import 'package:mirushin/features/player/presentation/widgets/trailer_controls.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:web/web.dart' as web;

void main() {
  test('ordinary media stays on the browser video backend', () {
    final engine = createPlayerEngine();
    addTearDown(engine.dispose);
    expect(engine, isA<VideoPlayerEngine>());
  });

  test('only canonical YouTube embed URLs can become frames', () async {
    final engine = createPlayerEngine(youtubeEmbed: true);
    addTearDown(engine.dispose);
    for (final url in [
      'https://example.org/embed/AbCdEf_1234',
      'https://www.youtube.com/embed/AbCdEf_1234?origin=example.org',
      'https://www.youtube.com/embed/../watch',
      'https://www.youtube.com/embed/',
    ]) {
      await expectLater(
        engine.open(PlayerSource(url: url)),
        throwsFormatException,
      );
    }
  });

  test(
    'the embed identifies the site without disclosing the page URL',
    () async {
      final engine =
          createPlayerEngine(youtubeEmbed: true) as WebYoutubeEmbedPlayerEngine;
      addTearDown(engine.dispose);
      await engine.open(
        const PlayerSource(url: 'https://www.youtube.com/embed/AbCdEf_1234'),
        autoplay: false,
      );
      await engine.play();
      final frame = web.HTMLIFrameElement();
      engine.configureFrame(frame);
      final src = Uri.parse(frame.src);
      expect(src.origin, 'https://www.youtube-nocookie.com');
      expect(src.path, '/embed/AbCdEf_1234');
      expect(src.queryParameters['origin'], web.window.location.origin);
      expect(src.queryParameters['autoplay'], '1');
      expect(src.queryParameters['playsinline'], '1');
      expect(frame.referrerPolicy, 'strict-origin');
      expect(frame.allowFullscreen, isTrue);
    },
  );

  testWidgets('only Back remains when the browser is too small for a trailer', (
    tester,
  ) async {
    final item = await YoutubeTrailerResolver().resolve(
      MediaItem.fromJson({
        'id': 'demo',
        'trailer': {'site': 'YouTube', 'id': 'https://youtu.be/AbCdEf_1234'},
      }),
    );
    final server = item.servers.single;
    final engine = createPlayerEngine(
      youtubeEmbed: server.id == 'youtube-trailer',
    );
    addTearDown(engine.dispose);
    expect(engine, isNot(isA<VideoPlayerEngine>()));
    await engine.open(PlayerSource(url: server.url), autoplay: false);
    await engine.play();
    expect(engine.rendersOwnTrailerControls, isFalse);
    expect(engine.value.hasVideoSurface, isTrue);
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.square(
            dimension: 210,
            child: BrowserTrailerViewport(
              backTooltip: 'Return',
              onExit: () => exits++,
              child: PlayerVideoSurface(
                controller: engine,
                stretchVertical: false,
                fillSurface: true,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(HtmlElementView), findsNothing);
    expect(find.text('YouTube'), findsNothing);
    expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
    await tester.tap(find.byTooltip('Return'));
    expect(exits, 1);
  });

  testWidgets(
    'Back keeps the app offsets and stays outside the same player on resize',
    (tester) async {
      const player = ValueKey('frame');
      const insets = EdgeInsets.only(left: 12, top: 24);
      Future<void> resize(Size size) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(padding: insets),
              child: SizedBox.fromSize(
                size: size,
                child: BrowserTrailerViewport(
                  backTooltip: 'Back',
                  onExit: () {},
                  child: const ColoredBox(key: player, color: Colors.black),
                ),
              ),
            ),
          ),
        ),
      );

      await resize(const Size(375, 580));
      final frame = find.byKey(player);
      final mounted = tester.element(frame);
      for (final size in [const Size(375, 580), const Size(620, 250)]) {
        await resize(size);
        final back = tester.getRect(find.byTooltip('Back'));
        final video = tester.getRect(frame);
        expect(back, const Rect.fromLTWH(42, 40, 36, 36));
        expect(back.overlaps(video), isFalse);
        expect(video.shortestSide, greaterThanOrEqualTo(200));
        expect(tester.element(frame), same(mounted));
        expect(find.byType(IconButton), findsOneWidget);
        expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
        expect(find.text('YouTube'), findsNothing);
        expect(find.byType(TextButton), findsNothing);
      }
    },
  );
}
