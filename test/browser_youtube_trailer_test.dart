@TestOn('browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/player/data/youtube_trailer_resolver.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/player/engine/player_engine_factory.dart';
import 'package:mirushin/features/player/engine/video_player_engine.dart';
import 'package:mirushin/features/player/engine/youtube_embed_player_engine_web.dart';
import 'package:mirushin/features/player/presentation/widgets/player_video_surface.dart';
import 'package:mirushin/features/player/presentation/widgets/trailer_controls.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:web/web.dart' as web;

// Browser widget tests do not serve the app's translation assets.
class _English extends LocalizationsDelegate<AppLocalizations> {
  const _English();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'en';

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale, const {}, const {}));

  @override
  bool shouldReload(_English old) => false;
}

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

  testWidgets('the header remains usable when the player would be too small', (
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
    expect(engine.value.hasVideoSurface, isTrue);
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [_English()],
        home: Scaffold(
          body: SizedBox.square(
            dimension: 199,
            child: TrailerViewport(
              videoId: item.externalIds['youtube'],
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
    expect(find.byType(PlayerVideoSurface), findsNothing);
    expect(find.text('YouTube'), findsNothing);
    expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
    expect(find.byTooltip('Copy link'), findsOneWidget);
    await tester.tap(find.text('Back'));
    expect(exits, 1);
  });

  testWidgets(
    'Back and Copy stay above the same player across viewport changes',
    (tester) async {
      const player = ValueKey('frame');
      const insets = EdgeInsets.only(left: 12, top: 24);
      Future<void> resize(Size size) => tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_English()],
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(padding: insets),
              child: SizedBox.fromSize(
                size: size,
                child: TrailerViewport(
                  videoId: 'AbCdEf_1234',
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
      for (final size in const [
        Size(375, 580),
        Size(620, 320),
        Size(212, 276),
      ]) {
        await resize(size);
        final back = tester.getRect(find.text('Back'));
        final copy = tester.getRect(
          find
              .ancestor(
                of: find.byIcon(Icons.copy_rounded),
                matching: find.byWidgetPredicate(
                  (widget) => widget is TextButton || widget is IconButton,
                ),
              )
              .first,
        );
        final video = tester.getRect(frame);
        expect(back.left, greaterThanOrEqualTo(insets.left));
        expect(back.top, greaterThanOrEqualTo(insets.top));
        expect(back.bottom, lessThanOrEqualTo(video.top));
        expect(copy.bottom, lessThanOrEqualTo(video.top));
        expect(copy.right, greaterThan(size.width - 64));
        expect(video.shortestSide, greaterThanOrEqualTo(200));
        expect(tester.element(frame), same(mounted));
        expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
        expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
        expect(find.byType(HtmlElementView), findsNothing);
      }
    },
  );
}
