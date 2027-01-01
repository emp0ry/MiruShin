import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/addons/presentation/addon_page_reader.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/features/reader/reader_document.dart';
import 'package:mirushin/features/reader/reader_resources.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Browser widget tests have no asset server while setUpAll runs.
class _Strings extends LocalizationsDelegate<AppLocalizations> {
  const _Strings();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<AppLocalizations> load(Locale locale) async =>
      AppLocalizations(locale, const {}, const {});
  @override
  bool shouldReload(_Strings old) => false;
}

Future<Uint8List> _pageBytes(WidgetTester t, {int height = 10}) async {
  final bytes = await t.runAsync(() async {
    final rec = ui.PictureRecorder();
    Canvas(rec).drawColor(Colors.green, BlendMode.src);
    final picture = rec.endRecording();
    final bitmap = await picture.toImage(10, height);
    picture.dispose();
    final data = await bitmap.toByteData(format: ui.ImageByteFormat.png);
    bitmap.dispose();
    return data!.buffer.asUint8List();
  });
  return bytes!;
}

Future<void> _waitUntil(WidgetTester t, bool Function() ready) async {
  for (var i = 0; i < 70 && !ready(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 20));
  }
  await t.pump();
  expect(ready(), isTrue);
}

Future<void> _toggleAutoNext(WidgetTester t) async {
  await t.tap(find.byTooltip('Reader settings'));
  await t.pumpAndSettle();
  final toggle = find.text('Open next chapter automatically');
  await t.scrollUntilVisible(
    toggle.hitTestable(),
    180,
    scrollable: find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await t.pumpAndSettle();
  await t.tap(toggle);
  await t.pumpAndSettle();
  await t.tap(find.byType(CloseButton));
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final zoomed in [false, true]) {
    testWidgets(
      'finger release coasts, next touch stops both axes, zoomed=$zoomed',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        final bytes = await _pageBytes(t, height: zoomed ? 10 : 100);
        var ready = false;
        await t.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [_Strings()],
            home: AddonPageReader(
              title: 'Motion',
              count: 3,
              initialPage: 0,
              rtl: false,
              read: (_) async => bytes,
              onPage: (_) async {
                ready = true;
              },
            ),
          ),
        );
        await _waitUntil(t, () => ready);
        const center = Offset(400, 300);
        if (zoomed) {
          await t.tapAt(center);
          await t.pump(const Duration(milliseconds: 80));
          await t.tapAt(center);
        }
        await t.pumpAndSettle();
        ScrollController axis(Axis a) => t
            .widgetList<SingleChildScrollView>(
              find.byType(SingleChildScrollView),
            )
            .singleWhere((w) => w.scrollDirection == a)
            .controller!;
        Offset position() =>
            Offset(axis(Axis.horizontal).offset, axis(Axis.vertical).offset);
        final start = position();
        await t.flingFrom(center, Offset(zoomed ? -90 : 0, -100), 1000);
        final release = position();
        expect(release.dy, greaterThan(start.dy));
        await t.pump();
        await t.pump(const Duration(milliseconds: 80));
        final moved = position();
        expect(moved.dy, greaterThan(release.dy + 10));
        if (zoomed) expect(moved.dx, greaterThan(release.dx + 10));
        final stop = await t.startGesture(center);
        await t.pump(const Duration(milliseconds: 160));
        expect(position(), moved);
        await stop.up();
        await t.pump(const Duration(milliseconds: 400));
        expect(position(), moved);
        expect(find.byTooltip('Reader settings').hitTestable(), findsNothing);
        final held = await t.startGesture(center);
        await held.moveBy(const Offset(0, 50));
        await held.moveBy(const Offset(0, 60));
        await t.pump(const Duration(milliseconds: 200));
        final releasedSlowly = position();
        expect(releasedSlowly.dy, lessThan(moved.dy));
        await held.up();
        await t.pumpAndSettle();
        expect(position(), releasedSlowly);
        await t.flingFrom(center, Offset(zoomed ? -60 : 0, -80), 1000);
        final released = position();
        await t.pumpAndSettle();
        final coast = (position() - released).distance;
        expect(coast, inInclusiveRange(30, zoomed ? 105 : 135));
        await t.pumpWidget(const SizedBox());
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }
  testWidgets(
    'page picker previews without loading, cancels and confirms one destination',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final requests = <int>[];
      final seen = <int>[];
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: AddonPageReader(
            title: 'Chapter 8.5',
            count: 11,
            rtl: false,
            initialPage: 2,
            read: (index) async {
              requests.add(index);
              throw StateError('offline');
            },
            onPage: (index) async {
              seen.add(index);
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(requests, [2]);
      await t.tap(find.text('3 / 11'));
      await t.pumpAndSettle();
      await t.tap(find.byType(Slider));
      await t.pumpAndSettle();
      expect(find.text('6 / 11'), findsOneWidget);
      expect(requests, [2]);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(requests, [2]);
      await t.sendKeyEvent(LogicalKeyboardKey.keyG);
      await t.pumpAndSettle();
      await t.tap(find.byType(Slider));
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      expect(requests, [2, 5]);
      expect(find.text('Return to position'), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pumpAndSettle();
      expect(requests, [2, 5, 10, 0]);
      expect(seen, isEmpty);
    },
  );

  testWidgets(
    'reader only saves rendered pages, retries, reopens and completes once',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var journal = PortableJournal(prefs, 'test');
      await journal.persist();
      const key = 'r.mal.manga.2';
      final bytes = await _pageBytes(t);
      final seen = <int>[];
      final requests = <int>[];
      var fail = true;
      var finished = 0;
      Future<void> waitFor(int n) => _waitUntil(t, () => seen.length == n);

      Widget reader() => MaterialApp(
        localizationsDelegates: const [_Strings()],
        home: AddonPageReader(
          title: 'fixture',
          prefetch: true,
          count: 3,
          rtl: true,
          initialPage: journal.resume(key)?.offset ?? 0,
          read: (i) async {
            requests.add(i);
            if (i == 1 && fail) {
              if (requests.where((e) => e == 1).length == 2) fail = false;
              throw StateError('offline');
            }
            return bytes;
          },
          onPage: (i) async {
            await journal.checkpoint(key, (season: 0, part: 11.5, offset: i));
            seen.add(i);
          },
          onFinish: (auto) async {
            expect(auto, false);
            finished++;
            return true;
          },
        ),
      );
      await t.pumpWidget(reader());
      await waitFor(1);
      expect(requests, [0, 1]);
      // A square image is centered between 100px gutters in this viewport.
      // Doubling it around the center should expose equal margins on both sides.
      await t.tapAt(const Offset(400, 300));
      await t.pump(const Duration(milliseconds: 80));
      await t.tapAt(const Offset(400, 300));
      await t.pump();
      await t.pump();
      final across = t
          .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .singleWhere((v) => v.scrollDirection == Axis.horizontal)
          .controller!;
      expect(across.offset, closeTo(across.position.maxScrollExtent / 2, 0.01));
      expect(across.offset, greaterThan(0));
      await t.sendKeyEvent(LogicalKeyboardKey.digit0);
      await t.pump();
      await t.pump();
      expect(across.offset, 0);
      await t.tap(find.byTooltip('Next page'));
      await t.pump();
      await t.pump();
      expect(find.text('Retry'), findsOneWidget);
      expect(seen, [0]);
      expect(journal.resume(key)!.offset, 0);
      await t.tap(find.text('Retry'));
      await t.pump();
      await waitFor(2);
      await t.pumpWidget(const SizedBox.shrink());
      journal = PortableJournal(prefs, 'test')..restore();
      expect(journal.resume(key), (season: 0, part: 11.5, offset: 1));
      await t.pumpWidget(reader());
      await waitFor(3);
      final count = requests.length;
      expect(find.text('2 / 3'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      await waitFor(4);
      expect(requests.length, count);
      await t.tap(find.text('Mark chapter read'));
      await t.pumpAndSettle();
      expect(finished, 1);
      expect(find.text('Mark chapter read'), findsNothing);
      expect(seen, [0, 1, 1, 2]);
    },
  );

  testWidgets(
    'a long strip preloads one page only after the current page renders',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final bytes = await _pageBytes(t, height: 100);
      final gate = Completer<void>();
      final nextPage = Completer<void>();
      final requests = <int>[], seen = <int>[];
      final positions = <double>[];
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: AddonPageReader(
            title: 'Strip',
            count: 3,
            rtl: false,
            initialPage: 0,
            read: (i) async {
              requests.add(i);
              if (i == 0) await gate.future;
              if (i == 1) await nextPage.future;
              return bytes;
            },
            onPage: (i) async => seen.add(i),
            onPosition: (_, progress) => positions.add(progress),
          ),
        ),
      );
      await t.pump();
      await t.pump();
      expect(requests, [0]);
      gate.complete();
      await _waitUntil(t, () => seen.isNotEmpty);
      await t.pumpAndSettle();
      expect(requests, [0, 1]);
      expect(seen, [0]);
      final scroll = t
          .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .singleWhere((v) => v.scrollDirection == Axis.vertical)
          .controller!;
      final drag = await t.startGesture(const Offset(360, 410));
      await drag.moveBy(const Offset(0, -50));
      await t.pump();
      await drag.moveBy(const Offset(0, -60));
      await t.pump();
      final before = scroll.offset;
      expect(before, greaterThan(0));
      await t.pump(const Duration(milliseconds: 400));
      final saves = positions.length;
      nextPage.complete();
      await t.pumpAndSettle();
      // A rebuild unrelated to movement should leave the checkpoint alone.
      await t.sendKeyEvent(LogicalKeyboardKey.keyH);
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      expect(positions, hasLength(saves));
      expect(scroll.offset, closeTo(before, .01));
      await drag.moveBy(const Offset(0, -70));
      await t.pump();
      expect(scroll.offset, closeTo(before + 70, .01));
      await drag.up();
      scroll.jumpTo(8001);
      await _waitUntil(t, () => seen.contains(1));
      await t.pumpAndSettle();
      expect(requests, [0, 1, 2]);
      expect(seen, [0, 1]);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a spread prepares both pages of the next turn without advancing',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final bytes = await _pageBytes(t);
      final requests = <int>[], seen = <int>[];
      final gate = Completer<void>();
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: AddonPageReader(
            title: 'Spread',
            count: 5,
            rtl: true,
            initialPage: 1,
            read: (i) async {
              requests.add(i);
              await gate.future;
              return bytes;
            },
            onPage: (i) async => seen.add(i),
          ),
        ),
      );
      await t.pump();
      await t.pump();
      for (var i = 0; i < ReadingMode.spread.index; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.keyM);
        await t.pump();
        await t.pump();
      }
      expect(requests, isNot(contains(3)));
      gate.complete();
      await _waitUntil(t, () => seen.isNotEmpty);
      await t.pumpAndSettle();
      expect(requests.where((i) => i == 3), hasLength(1));
      expect(requests.where((i) => i == 4), hasLength(1));
      expect(seen, [1]);
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await _waitUntil(t, () => seen.contains(3));
      await t.pumpAndSettle();
      final pages = t.widgetList<ReaderImage>(find.byType(ReaderImage));
      expect(pages.map((p) => p.index), [3, 4]);
      for (final i in [3, 4]) {
        expect(requests.where((page) => page == i), hasLength(1));
      }
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a delayed spread partner does not finish the chapter early', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final first = await _pageBytes(t, height: 15);
    final second = await _pageBytes(t, height: 16);
    final gate = Completer<void>();
    final requests = <int>[], seen = <int>[];
    final positions = <double>[];
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [_Strings()],
        home: AddonPageReader(
          title: 'Last turn',
          count: 3,
          rtl: true,
          initialPage: 0,
          read: (i) async {
            requests.add(i);
            if (i == 2) await gate.future;
            return i == 2 ? second : first;
          },
          onPage: (i) async => seen.add(i),
          onPosition: (_, progress) => positions.add(progress),
        ),
      ),
    );
    await _waitUntil(t, () => seen.contains(0));
    for (var i = 0; i < ReadingMode.spread.index; i++) {
      // Cycling through horizontal strip mode can request page 2, then
      // cancel it in single mode. Only count reads in spread mode.
      if (i == ReadingMode.spread.index - 1) requests.clear();
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pump();
      await t.pump();
    }
    await _waitUntil(t, () => requests.contains(2));
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _waitUntil(t, () => seen.contains(1));
    await t.pump(const Duration(milliseconds: 500));
    expect(positions, isNot(contains(1.0)));
    gate.complete();
    await _waitUntil(t, () => positions.contains(1.0));
    expect(requests.where((i) => i == 2), hasLength(1));
    expect(seen, [0, 1]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('late page dimensions do not split a zoomed offline spread', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final first = await _pageBytes(t, height: 15);
    final second = await _pageBytes(t, height: 9);
    final gate = Completer<void>();
    final seen = <int>[];
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [_Strings()],
        home: AddonPageReader(
          title: 'Offline',
          count: 3,
          rtl: false,
          initialPage: 1,
          source: ReaderSourceAdapter(
            identity: 'offline',
            title: 'Book',
            chapters: [ReaderChapter('chapter', 'Chapter')],
            index: 0,
            select: (_) {},
            offline: true,
          ),
          read: (i) async {
            if (i == 2) await gate.future;
            return i == 2 ? second : first;
          },
          onPage: (i) async => seen.add(i),
        ),
      ),
    );
    await _waitUntil(t, () => seen.contains(1));
    for (var i = 0; i < ReadingMode.spread.index; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pump();
      await t.pump();
    }
    await t.sendKeyEvent(LogicalKeyboardKey.equal);
    await t.pump();
    await t.pump();
    final before = t.getRect(find.byKey(const ValueKey(1)));
    gate.complete();
    await t.pumpAndSettle();
    expect(find.byType(ReaderImage), findsNWidgets(2));
    expect(t.getRect(find.byKey(const ValueKey(1))), before);
    expect(
      t.getRect(find.byKey(const ValueKey(2))).left,
      greaterThan(before.right),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.digit0);
    await t.pumpAndSettle();
    // At fit, a landscape scan gets its own turn again.
    expect(find.byType(ReaderImage), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await t.pumpAndSettle();
    expect(t.widget<ReaderImage>(find.byType(ReaderImage)).index, 2);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'chapter actions use the skip style and auto-next hides the end button',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final bytes = await _pageBytes(t);
      final seen = <int>[];
      final finishes = <bool>[];
      var next = 0;
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: AddonPageReader(
            title: 'Actions',
            count: 2,
            rtl: false,
            initialPage: 0,
            read: (i) async => bytes,
            onPage: (i) async => seen.add(i),
            autoFinish: true,
            onFinish: (automatic) async {
              finishes.add(automatic);
              return true;
            },
            nextChapter: ({entry = ReaderChapterEntry.resume}) => next++,
          ),
        ),
      );
      await _waitUntil(t, () => seen.contains(0));
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await _waitUntil(t, () => seen.contains(1));
      final button = find.byKey(const ValueKey('reader-next-chapter'));
      expect(button, findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.equal);
      await t.pumpAndSettle();
      expect(button, findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.digit0);
      await t.pumpAndSettle();
      expect(button, findsOneWidget);
      for (final label in ['Mark chapter read', 'Next chapter']) {
        final action = find.ancestor(
          of: find.text(label),
          matching: find.bySubtype<FilledButton>(),
        );
        final style = t.widget<FilledButton>(action).style!;
        expect(
          style.backgroundColor!.resolve({}),
          Colors.black.withValues(alpha: .85),
        );
        expect(style.foregroundColor!.resolve({}), Colors.white);
        expect(style.side!.resolve({})!.color, Colors.white24);
      }
      await _toggleAutoNext(t);
      expect(button, findsNothing);
      expect(find.text('Next chapter'), findsNothing);
      expect(find.byTooltip('Next chapter'), findsNothing);
      expect(find.text('Mark chapter read'), findsOneWidget);
      expect(next, 0);
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      expect(next, 1);
      expect(finishes, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('auto-next waits for both axes of a diagonal fling', (t) async {
    SharedPreferences.setMockInitialValues({});
    final bytes = await _pageBytes(t);
    var ready = false;
    var next = 0;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [_Strings()],
        home: AddonPageReader(
          title: 'Diagonal pan',
          count: 1,
          initialPage: 0,
          rtl: false,
          read: (_) async => bytes,
          onPage: (_) async => ready = true,
          nextChapter: ({entry = ReaderChapterEntry.resume}) => next++,
        ),
      ),
    );
    await _waitUntil(t, () => ready);
    await _toggleAutoNext(t);
    const center = Offset(400, 300);
    await t.tapAt(center);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(center);
    await t.pumpAndSettle();
    await t.flingFrom(const Offset(400, 420), const Offset(-54, -245), 1550);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    final views = t.widgetList<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    ScrollPosition axis(Axis a) =>
        views.singleWhere((w) => w.scrollDirection == a).controller!.position;
    expect(axis(Axis.vertical).extentAfter, closeTo(0, 1));
    expect(axis(Axis.horizontal).isScrollingNotifier.value, isTrue);
    expect(next, 0);
    // The 750ms delay starts when both axes stop, not at the first edge.
    await t.pump(const Duration(milliseconds: 760));
    expect(next, 0);
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    expect(next, 1);
    await t.pumpWidget(const SizedBox());
  });

  for (final interrupt in [false, true]) {
    testWidgets(
      'auto-next waits for release and progress, new touch=$interrupt',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        final bytes = await _pageBytes(t);
        var ready = false;
        var next = 0;
        final saved = Completer<bool>();
        var writes = 0;
        await t.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [_Strings()],
            home: AddonPageReader(
              title: 'Last page',
              count: 1,
              rtl: false,
              initialPage: 0,
              read: (i) async => bytes,
              onPage: (i) async {
                ready = true;
              },
              autoFinish: true,
              onFinish: (automatic) {
                writes++;
                return saved.future;
              },
              nextChapter: ({entry = ReaderChapterEntry.resume}) => next++,
            ),
          ),
        );
        await _waitUntil(t, () => ready);
        await _toggleAutoNext(t);
        const center = Offset(400, 300);
        await t.tapAt(center);
        await t.pump(const Duration(milliseconds: 80));
        await t.tapAt(center);
        await t.pumpAndSettle();
        final finger = await t.startGesture(const Offset(400, 430));
        await finger.moveBy(const Offset(-60, -325));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(next, 0);
        expect(find.byKey(const ValueKey('reader-next-chapter')), findsNothing);
        await finger.up();
        await t.pump(const Duration(seconds: 1));
        expect(writes, 1);
        expect(next, 0);
        if (interrupt) {
          final back = await t.startGesture(center);
          await back.moveBy(const Offset(0, 120));
          await back.up();
          await t.pump();
        }
        saved.complete(true);
        await t.pumpAndSettle();
        expect(writes, 1);
        expect(next, interrupt ? 0 : 1);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
}
