import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/presentation/addon_artwork.dart';
import 'package:mirushin/features/addons/presentation/source_selection_widgets.dart';

void main() {
  test(
    'iOS source rows use canvas thumbnails without changing other artwork',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const url = 'https://artwork.example.org/cover.png';
      const fallback = SizedBox.shrink();
      for (final size in <double?>[null, 28]) {
        final tile =
            addonArtwork(url, fallback, sourceRow: true, size: size) as Image;
        expect(tile.image, isNot(isA<NetworkImage>()));
        final key = await tile.image.obtainKey(ImageConfiguration.empty);
        expect(key, (
          url: url,
          width: size == null ? 216 : 84,
          height: size == null ? 144 : 84,
          fit: BoxFit.cover,
          thumbnail: true,
        ));
      }
      expect(
        addonArtwork('http://artwork.example.org/x', fallback, sourceRow: true),
        same(fallback),
      );
      expect((addonArtwork(url, fallback) as Image).image, isA<NetworkImage>());
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(
        (addonArtwork(url, fallback, sourceRow: true) as Image).image,
        isA<NetworkImage>(),
      );
    },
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
