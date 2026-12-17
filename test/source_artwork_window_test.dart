import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/presentation/source_selection_widgets.dart';

void main() {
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
