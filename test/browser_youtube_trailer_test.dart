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
import 'package:mirushin/shared/models/media_item.dart';
import 'package:url_launcher/link.dart';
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

  testWidgets(
    'a resolved trailer has its own controls and an exit on small screens',
    (tester) async {
      final item = await YoutubeTrailerResolver().resolve(
        MediaItem.fromJson({
          'id': 'demo',
          'trailer': {'site': 'YouTube', 'id': 'https://youtu.be/AbCdEf_1234'},
        }),
      );
      final server = item.servers.single;
      final engine = createPlayerEngine(
        youtubeEmbed: server.id == 'youtube-trailer',
        trailerBackLabel: 'Return',
      );
      addTearDown(engine.dispose);
      expect(engine, isNot(isA<VideoPlayerEngine>()));
      await engine.open(PlayerSource(url: server.url), autoplay: false);
      await engine.play();
      expect(engine.rendersOwnTrailerControls, isTrue);
      expect(engine.value.hasVideoSurface, isTrue);

      // Smaller than YouTube's minimum viewport. No network requests here.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 210,
              child: PlayerVideoSurface(
                controller: engine,
                stretchVertical: false,
                fillSurface: true,
              ),
            ),
          ),
        ),
      );
      expect(find.byType(HtmlElementView), findsNothing);
      expect(find.text('YouTube'), findsOneWidget);
      final link = tester.widget<Link>(find.byType(Link));
      expect(
        link.uri.toString(),
        'https://www.youtube.com/watch?v=AbCdEf_1234',
      );
      expect(link.target, LinkTarget.blank);
      final command = engine.uiCommands.first;
      await tester.tap(find.byTooltip('Return'));
      await tester.pump();
      expect(await command, PlayerEngineUiCommand.exitPlayer);
    },
  );
}
