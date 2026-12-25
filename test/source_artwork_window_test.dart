import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/presentation/addon_artwork.dart';
import 'package:mirushin/features/addons/presentation/source_artwork_stub.dart'
    if (dart.library.js_interop) 'package:mirushin/features/addons/presentation/source_artwork_web.dart';
import 'package:mirushin/features/addons/presentation/source_selection_widgets.dart';

void main() {
  test(
    'iOS source rows avoid pixel readback without changing other artwork',
    () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const url = 'https://artwork.example.org/cover.png';
      const fallback = SizedBox.shrink();
      for (final size in <double?>[null, 28]) {
        final tile = addonArtwork(url, fallback, sourceRow: true, size: size);
        expect(tile, isNot(isA<Image>()));
        expect(tile, isNot(same(fallback)));
        expect(tile.key, ValueKey((url, size, false)));
      }
      expect(
        addonArtwork('http://artwork.example.org/x', fallback, sourceRow: true),
        same(fallback),
      );
      expect((addonArtwork(url, fallback) as Image).image, isA<NetworkImage>());
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(sourceArtworkLayer(fallback), same(fallback));
      expect(
        (addonArtwork(url, fallback, sourceRow: true) as Image).image,
        isA<NetworkImage>(),
      );
    },
    skip: !kIsWeb,
  );

  testWidgets(
    'one non-interactive browser layer for the whole iOS list',
    (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: sourceArtworkLayer(
              Column(
                children: [
                  for (var i = 0; i < 4; i++)
                    SourceResultTile(
                      title: 'Result $i',
                      selected: false,
                      onTap: () => tapped = true,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(HtmlElementView), findsOneWidget);
      await tester.tap(find.text('Result 1'));
      await tester.pump();
      expect(tapped, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(find.byType(HtmlElementView), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    skip: !kIsWeb,
  );

  testWidgets('Find Sources keeps rows but releases distant artwork', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final extra = ValueNotifier<double>(0);
    addTearDown(extra.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                ValueListenableBuilder<double>(
                  valueListenable: extra,
                  builder: (_, height, _) => SizedBox(height: height),
                ),
                for (var i = 0; i < 45; i++)
                  SizedBox(
                    height: 80,
                    child: Row(
                      children: [
                        Text('row $i'),
                        SizedBox.square(
                          dimension: 48,
                          child: SourceArtworkWindow(child: Text('image $i')),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('row 44'), findsOneWidget);
    expect(find.text('image 0'), findsOneWidget);
    expect(find.text('image 44'), findsNothing);
    final extent = scroll.position.maxScrollExtent;
    scroll.jumpTo(extent);
    await tester.pumpAndSettle();
    expect(find.text('image 0'), findsNothing);
    expect(find.text('image 44'), findsOneWidget);
    expect(scroll.position.maxScrollExtent, extent);
    // A preceding addon completes and inserts more results above this one.
    extra.value = 1200;
    await tester.pumpAndSettle();
    expect(find.text('image 44'), findsNothing);
    extra.value = 0;
    await tester.pumpAndSettle();
    expect(find.text('image 44'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
