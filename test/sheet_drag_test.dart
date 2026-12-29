import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/widgets/sheet_drag_handle.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/addons/presentation/stream_ready_sheet.dart';
import 'package:mirushin/features/library/presentation/library_collection.dart';
import 'package:mirushin/features/library/presentation/library_collection_controls.dart';
import 'package:mirushin/features/tracking/application/anilist_favorite_provider.dart';
import 'package:mirushin/features/tracking/presentation/anilist_entry_editor.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';

import 'support/library_test_labels.dart';

const _title = MediaItem(
  id: 'anilist:21',
  title: 'Example title',
  originalTitle: 'Example title',
  overview: '',
  type: MediaType.anime,
  year: 1999,
  posterUrl: '',
  backdropUrl: '',
  rating: 0,
  genres: [],
  sourceProvider: 'Test',
  externalIds: {'anilist': '21'},
  statusLabel: '',
);

Future<void> _open(WidgetTester tester, Widget home, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [anilistFavoriteProvider.overrideWithBuild((ref, _) => {})],
      child: MaterialApp(
        theme: AppTheme.dark(),
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          dragDevices: {PointerDeviceKind.mouse, PointerDeviceKind.touch},
        ),
        localizationsDelegates: const [LibraryTestLabels()],
        home: Scaffold(body: Center(child: home)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _checkDrag(
  WidgetTester tester, {
  required Finder target,
  required PointerDeviceKind kind,
}) async {
  final sheet = find.byType(BottomSheet);
  final scroll = find
      .descendant(of: sheet, matching: find.byType(Scrollable))
      .first;
  final position = tester.state<ScrollableState>(scroll).position;
  final initialTop = tester.getTopLeft(sheet).dy;
  final center = tester.getCenter(target);
  await tester.dragFrom(
    tester.getCenter(scroll),
    const Offset(0, -135),
    kind: kind,
  );
  await tester.pumpAndSettle();
  final scrolled = position.pixels;
  expect(scrolled, greaterThan(0));
  expect(tester.getCenter(target), center);
  expect(tester.getTopLeft(sheet).dy, initialTop);
  await tester.dragFrom(center, const Offset(0, 55), kind: kind);
  await tester.pumpAndSettle();
  expect(tester.getTopLeft(sheet).dy, closeTo(initialTop, .01));
  expect(position.pixels, scrolled);

  final drag = await tester.startGesture(center, kind: kind);
  await drag.moveBy(const Offset(0, 30));
  await tester.pump();
  await drag.moveBy(const Offset(0, 60));
  await tester.pump();
  expect(tester.getTopLeft(sheet).dy, greaterThan(initialTop + 45));
  expect(position.pixels, scrolled);
  await drag.moveBy(Offset(0, tester.getSize(sheet).height * .65));
  await tester.pump();
  await drag.up();
  await tester.pumpAndSettle();
  expect(sheet, findsNothing);
}

Future<void> _openEditor(WidgetTester tester, Size size) async {
  await _open(
    tester,
    Consumer(
      builder: (context, ref, _) => FilledButton(
        onPressed: () => showAniListEntryEditor(
          context,
          ref: ref,
          entry: AniListAnimeListEntry(
            id: 0,
            status: AniListListStatus.current,
            progress: 3,
            mediaItem: _title,
          ),
          status: AniListListStatus.current,
          progress: 3,
          score: null,
          notes: '',
          repeat: 0,
          scoreFormat: 'POINT_10_DECIMAL',
        ),
        child: const Text('Edit'),
      ),
    ),
    size,
  );
  await tester.tap(find.text('Edit'));
  await tester.pumpAndSettle();
}

void main() {
  for (final mouse in [false, true]) {
    testWidgets(
      'editor drags from ${mouse ? 'title with mouse' : 'grip with touch'} after scrolling',
      (tester) async {
        await _openEditor(
          tester,
          mouse ? const Size(1200, 520) : const Size(360, 680),
        );
        await _checkDrag(
          tester,
          target: mouse
              ? find.text(_title.title)
              : find.byType(SheetDragHandle),
          kind: mouse ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
        );
      },
    );
  }

  testWidgets('a landscape keyboard keeps the draft and a reachable grip', (
    tester,
  ) async {
    await _openEditor(tester, const Size(680, 320));
    final progress = find.byType(TextField).first;
    await tester.enterText(progress, '17');
    tester.view.viewInsets = const FakeViewPadding(bottom: 190);
    await tester.pumpAndSettle();
    expect(find.byType(SheetDragHandle).hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(progress).controller?.text, '17');
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.text(_title.title).hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(progress).controller?.text, '17');
  });

  testWidgets('Choose Stream keeps its title and Play remains reachable', (
    tester,
  ) async {
    final servers = List.generate(
      24,
      (i) => NormalizedServer(id: '$i', title: 'Server $i', streamUrl: '$i'),
    );
    final bundle = NormalizedStreamBundle(
      addonId: 'test',
      episode: const LegacyJsEpisode(
        number: 1,
        href: '1',
        title: '',
        image: '',
        description: '',
        duration: '',
      ),
      selectedServer: servers.first,
      availableServers: servers,
    );
    NormalizedStreamBundle? played;
    await _open(
      tester,
      Builder(
        builder: (context) => FilledButton(
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (_) => StreamReadySheet(
              bundle: bundle,
              onPlay: (value) => played = value,
            ),
          ),
          child: const Text('Open'),
        ),
      ),
      const Size(320, 360),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Play').hitTestable(), findsOneWidget);
    await _checkDrag(
      tester,
      target: find.text('Choose Stream'),
      kind: PointerDeviceKind.touch,
    );
    expect(played, isNull);
    tester.view.physicalSize = const Size(640, 220);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Play'), 160);
    await tester.pumpAndSettle();
    expect(find.text('Choose Stream').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Play'));
    expect(played?.selectedServer, servers.first);
  });

  testWidgets(
    'sort list keeps a drag area and a drag does not select an option',
    (tester) async {
      LibrarySort? selected;
      await _open(
        tester,
        LibraryCollectionActions(
          sort: LibrarySort.addedNewest,
          onSorted: (value) => selected = value,
          filters: LibraryFilters(),
          onFilter: () {},
          manga: false,
        ),
        const Size(740, 320),
      );
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await _checkDrag(
        tester,
        target: find.byType(SheetDragHandle),
        kind: PointerDeviceKind.touch,
      );
      expect(selected, isNull);
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title A–Z'));
      await tester.pumpAndSettle();
      expect(selected, LibrarySort.titleAZ);
      expect(find.byType(BottomSheet), findsNothing);
    },
  );
}
