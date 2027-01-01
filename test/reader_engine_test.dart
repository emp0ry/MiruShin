import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/reader/novel_layout.dart';
import 'package:mirushin/features/reader/novel_parser.dart';
import 'package:mirushin/features/reader/reader_actions.dart';
import 'package:mirushin/features/reader/reader_document.dart';
import 'package:mirushin/features/reader/reader_page.dart';
import 'package:mirushin/features/reader/reader_resources.dart';
import 'package:mirushin/features/reader/reader_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

class _DelayedTiles extends ReaderResourceManager {
  _DelayedTiles()
    : super((_, _) => throw StateError('unexpected read'), (_, _) {});
  final gate = Completer<Uint8List>();

  @override
  Future<Uint8List> tile(
    int i,
    Uint8List bytes,
    int top,
    int height,
    int width,
  ) => gate.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('panel settings preserve earlier pinned values and stay local', () {
    final prefs = ReaderPreferences()..apply({'pinned': 1});
    expect(prefs.panelMode, ReaderPanelMode.pinned);
    prefs[ReaderOption.pinned] = ReaderPanelMode.tapOnly.index;
    expect(
      (ReaderPreferences()..apply(prefs.json())).panelMode,
      ReaderPanelMode.tapOnly,
    );
    expect(prefs.json(portable: true), isEmpty);
    prefs.reset();
    expect(prefs.panelMode, ReaderPanelMode.autoHide);
  });

  Uint8List pageBytes() => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPgqmgHAAGZAQqWcLk1AAAAAElFTkSuQmCC',
  );

  Future<void> openManga(
    WidgetTester t,
    Size size, {
    ReaderSourceAdapter? source,
    int count = 3,
    bool rtl = true,
    Uint8List? bytes,
  }) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [_Strings()],
        home: AddonPageReader(
          title: 'Manga',
          source: source,
          count: count,
          initialPage: 1,
          rtl: rtl,
          document: const ReaderDocument(sizes: {1: Size(600, 900)}),
          read: (_) async => bytes ?? (throw StateError('offline')),
          onPage: (_) async {},
          previousChapter: ({entry = ReaderChapterEntry.resume}) {},
          nextChapter: ({entry = ReaderChapterEntry.resume}) {},
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  for (final enabled in [true, false]) {
    testWidgets(
      '85% of rendered pages advances once with Auto Progress enabled=$enabled',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        final bytes = pageBytes();
        final seen = <int>[];
        final events = <bool>[];
        await t.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [_Strings()],
            home: AddonPageReader(
              title: 'Chapter 1',
              count: 20,
              initialPage: 15,
              rtl: false,
              autoFinish: enabled,
              read: (_) async => bytes,
              onPage: (i) async {
                seen.add(i);
              },
              onFinish: (automatic) async {
                events.add(automatic);
                return true;
              },
            ),
          ),
        );
        Future<void> waitForPage(int page) async {
          for (var n = 0; n < 60 && seen.lastOrNull != page; n++) {
            await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await t.pump(const Duration(milliseconds: 20));
          }
          await t.pump();
          expect(seen.lastOrNull, page);
        }

        await waitForPage(15);
        expect(events, isEmpty);
        await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await waitForPage(16);
        expect(events, enabled ? [true] : isEmpty);
        await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await waitForPage(17);
        await t.sendKeyEvent(LogicalKeyboardKey.end);
        await waitForPage(19);
        expect(events, enabled ? [true] : isEmpty);
      },
    );
  }

  testWidgets(
    'Android manga restores immersive mode after typing and cancels on exit',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const reader = MethodChannel('mirushin/reader');
      final requests = <bool>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(reader, (call) async {
        expect(call.method, 'setImmersive');
        requests.add(call.arguments as bool);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(reader, null));
      addTearDown(t.view.resetViewInsets);
      await openManga(t, const Size(390, 844));
      expect(requests, [true]);

      Future<void> typePage() async {
        await t.sendKeyEvent(LogicalKeyboardKey.keyG);
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), '2');
        t.view.viewInsets = const FakeViewPadding(bottom: 240);
        await t.pump();
        t.view.resetViewInsets();
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
      }

      await typePage();
      expect(requests, [true]);
      await t.pump(const Duration(seconds: 1));
      expect(requests, [true, true]);
      await typePage();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      expect(requests, [true, true, false]);
    },
    skip: kIsWeb,
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'desktop and web manga keep the fullscreen toggle on a narrow window',
    (t) async {
      await openManga(t, const Size(320, 568));
      expect(find.byTooltip('Fullscreen'), findsOneWidget);
    },
    variant: kIsWeb
        ? TargetPlatformVariant.all()
        : TargetPlatformVariant.desktop(),
  );

  testWidgets('a mobile reader panel drags down from its fixed title', (
    t,
  ) async {
    await openManga(t, const Size(320, 568));
    await t.tap(find.byTooltip('Reader settings'));
    await t.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    final title = find.text('Reader settings');
    final top = t.getTopLeft(title);
    final list = find.descendant(of: sheet, matching: find.byType(ListView));
    await t.drag(list, const Offset(0, -200));
    await t.pumpAndSettle();
    expect(t.getTopLeft(title), top);
    expect(find.text('Page overview').hitTestable(), findsNothing);
    await t.drag(title, const Offset(0, 350));
    await t.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.byType(AddonPageReader), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final (size, keyboard) in [
    (const Size(320, 568), 300.0),
    (const Size(568, 320), 176.0),
  ]) {
    testWidgets('chapter search leaves results above the keyboard at $size', (
      t,
    ) async {
      await openManga(
        t,
        size,
        source: ReaderSourceAdapter(
          identity: 'test',
          title: 'Manga',
          chapters: [ReaderChapter('1', 'First'), ReaderChapter('2', 'Second')],
          index: 0,
          select: (_) {},
        ),
      );
      await t.tap(find.byTooltip('Reader settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('Chapters').hitTestable().first);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Sec');
      t.view.padding = const FakeViewPadding(top: 24);
      t.view.viewInsets = FakeViewPadding(bottom: keyboard);
      addTearDown(t.view.reset);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Second').hitTestable(), findsOneWidget);
      expect(
        t.getBottomLeft(find.text('Second')).dy,
        lessThanOrEqualTo(size.height - keyboard),
      );
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('settings follow reading mode and actual scrolling', (t) async {
    await openManga(t, const Size(1100, 960));
    await t.tap(find.byTooltip('Reader settings'));
    await t.pumpAndSettle();
    final list = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    Future<void> reveal(String name, double step) async {
      await t.scrollUntilVisible(
        find.text(name).hitTestable(),
        step,
        scrollable: list,
      );
      await t.pumpAndSettle();
    }

    await reveal('Single page', 180);
    await t.tap(find.text('Single page'));
    await t.pumpAndSettle();
    expect(find.text('Reading width'), findsNothing);
    expect(find.text('Page spacing'), findsNothing);
    await reveal('Page interval', 180);
    expect(find.text('Speed'), findsNothing);
    await reveal('Vertical scroll', -180);
    await t.tap(find.text('Vertical scroll'));
    await t.pumpAndSettle();
    await reveal('Reading width', 180);
    expect(find.text('Page spacing'), findsOneWidget);
    await reveal('Speed', 180);
    expect(find.text('Page interval'), findsNothing);
    await t.tap(find.byType(CloseButton));
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('mouse wakes hidden controls and respects tap-only mode', (
    t,
  ) async {
    await openManga(t, const Size(1000, 720));
    final controls = find.byTooltip('Reader settings').hitTestable();
    expect(controls, findsOneWidget);
    final mouse = TestGesture(
      dispatcher: t.sendEventToBinding,
      kind: PointerDeviceKind.mouse,
      device: 12,
    );
    await mouse.addPointer(location: const Offset(320, 150));
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(controls, findsNothing);
    expect(
      t.binding.mouseTracker.debugDeviceActiveCursor(12),
      SystemMouseCursors.none,
    );
    await mouse.moveTo(const Offset(460, 160));
    await t.pumpAndSettle();
    expect(controls, findsOneWidget);
    expect(
      t.binding.mouseTracker.debugDeviceActiveCursor(12),
      SystemMouseCursors.basic,
    );
    final timeline = find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.label == 'Reading progress',
    );
    await mouse.moveTo(t.getCenter(timeline));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 5));
    expect(controls, findsOneWidget);
    await mouse.moveTo(const Offset(320, 150));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(controls, findsNothing);
    await mouse.moveTo(const Offset(360, 180));
    await t.pumpAndSettle();
    await t.tap(controls);
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('Tap only').hitTestable(),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Tap only'));
    await t.pumpAndSettle();
    await t.tap(find.byType(CloseButton));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 6));
    expect(controls, findsOneWidget);
    await t.tapAt(const Offset(460, 160));
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    expect(controls, findsNothing);
    await mouse.moveTo(const Offset(380, 160));
    await t.pumpAndSettle();
    expect(controls, findsNothing);
    expect(
      t.binding.mouseTracker.debugDeviceActiveCursor(12),
      SystemMouseCursors.basic,
    );
    await t.pump(const Duration(seconds: 5));
    expect(
      t.binding.mouseTracker.debugDeviceActiveCursor(12),
      SystemMouseCursors.none,
    );
    await mouse.removePointer();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'native cumulative and browser relative trackpad scales share an anchor',
    (t) async {
      await openManga(t, const Size(800, 600));
      const center = Offset(400, 300);
      final trackpad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      await trackpad.panZoomStart(center);
      await trackpad.panZoomUpdate(center, scale: 1.5);
      await trackpad.panZoomUpdate(center, scale: 2);
      await trackpad.panZoomEnd();
      await t.pumpAndSettle();
      expect(find.text('200%'), findsOneWidget);
      for (final scale in [1.25, 1.2]) {
        t.binding.handlePointerEvent(
          PointerScaleEvent(position: center, scale: scale),
        );
      }
      await t.pumpAndSettle();
      expect(find.text('300%'), findsOneWidget);
      final across = t
          .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .singleWhere((v) => v.scrollDirection == Axis.horizontal)
          .controller!;
      // The view now scales the fitted margins as well as the page.
      final rect = t.getRect(find.byKey(const ValueKey(1)));
      expect(rect.width, closeTo(1200, .01));
      expect((rect.center - center).distance, lessThan(.01));
      expect(across.offset, closeTo(across.position.maxScrollExtent / 2, .01));
      await t.tap(find.text('300%'));
      await t.pumpAndSettle();
      expect(across.offset, 0);
      expect(find.text('100%'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

  for (final size in [
    const Size(320, 568),
    const Size(390, 844),
    const Size(844, 390),
  ]) {
    testWidgets(
      'zoom buttons and a two-finger pinch keep the same page at $size',
      (t) async {
        await openManga(t, size);
        await t.tap(find.byTooltip('Zoom in'));
        await t.pumpAndSettle();
        expect(find.text('125%'), findsOneWidget);
        await t.tap(find.byTooltip('Zoom out'));
        await t.pumpAndSettle();
        expect(find.text('100%'), findsOneWidget);
        final center = size.center(Offset.zero);
        final a = await t.startGesture(center - const Offset(50, 0));
        final b = await t.startGesture(center + const Offset(50, 0));
        await t.pump();
        await a.moveBy(const Offset(-50, 0));
        await b.moveBy(const Offset(50, 0));
        await t.pumpAndSettle();
        expect(find.text('200%'), findsOneWidget);
        await a.moveBy(const Offset(50, 0));
        await b.moveBy(const Offset(-50, 0));
        await t.pump();
        await a.up();
        await b.up();
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
        expect(find.text('100%').hitTestable(), findsOneWidget);
        expect(find.text('2 / 3'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'a pinch moves the image before painting even inside the letterbox',
    (t) async {
      await openManga(t, const Size(390, 844));
      final page = find.byKey(const ValueKey(1));
      const start = Offset(155, 290);
      final before = t.getRect(page);
      final a = await t.startGesture(start - const Offset(50, 0));
      final b = await t.startGesture(start + const Offset(50, 0));
      await t.pump();
      for (final scale in [1.2, 1.4, 1.6, 2.0, 1.3]) {
        await a.moveTo(start - Offset(50 * scale, 0));
        await b.moveTo(start + Offset(50 * scale, 0));
        late Rect painted;
        t.binding.addPostFrameCallback((_) => painted = t.getRect(page));
        await t.pump();
        final pixel = painted.topLeft + (start - before.topLeft) * scale;
        expect(
          (pixel - start).distance,
          lessThan(.1),
          reason: 'first frame at $scale',
        );
        expect(t.getRect(page).topLeft, painted.topLeft);
      }
      await a.up();
      await b.up();
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'staggered pinch release ignores finger jitter and never flings',
    (t) async {
      await openManga(t, const Size(390, 844));
      final page = find.byKey(const ValueKey(1));
      final a = await t.startGesture(const Offset(145, 422));
      final b = await t.startGesture(const Offset(245, 422));
      await t.pump();
      await a.moveBy(const Offset(-50, 0));
      await b.moveBy(const Offset(50, 0));
      await t.pump();
      final zoomed = t.getRect(page);
      await a.up(timeStamp: const Duration(milliseconds: 40));
      for (final ms in [48, 56, 64]) {
        await b.moveBy(
          const Offset(2, -2),
          timeStamp: Duration(milliseconds: ms),
        );
      }
      await t.pump();
      expect(t.getRect(page), zoomed);
      // The remaining finger can still deliberately reposition the picture.
      for (final ms in [72, 80, 88]) {
        await b.moveBy(
          const Offset(10, -8),
          timeStamp: Duration(milliseconds: ms),
        );
      }
      await t.pump();
      final panned = t.getRect(page);
      expect(panned.left, greaterThan(zoomed.left + 20));
      await b.up(timeStamp: const Duration(milliseconds: 90));
      await t.pumpAndSettle();
      expect(t.getRect(page), panned);
      await t.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('a pinch reverses at the edge without a dead zone', (t) async {
    await openManga(t, const Size(390, 844));
    final page = find.byKey(const ValueKey(1));
    final a = await t.startGesture(const Offset(60, 360));
    final b = await t.startGesture(const Offset(120, 360));
    await t.pump();
    await a.moveTo(const Offset(190, 360));
    await b.moveTo(const Offset(310, 360));
    await t.pump();
    expect(t.getTopLeft(page).dx, closeTo(0, .01));
    await a.moveBy(const Offset(-15, 0));
    await b.moveBy(const Offset(-15, 0));
    await t.pump();
    expect(t.getTopLeft(page).dx, closeTo(-15, .01));
    await a.up();
    await b.up();
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpWidget(const SizedBox());
  });

  for (final rtl in [false, true]) {
    testWidgets('pinch and double tap zoom the whole spread, RTL=$rtl', (
      t,
    ) async {
      const size = Size(900, 600);
      final bytes = pageBytes();
      await openManga(t, size, count: 5, rtl: rtl, bytes: bytes);
      for (var i = 0; i < ReadingMode.spread.index; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.keyM);
        await t.pumpAndSettle();
      }
      Rect page(int n) => t.getRect(
        find.byWidgetPredicate((w) => w is ReaderImage && w.index == n),
      );
      final first = page(1);
      final second = page(2);
      expect(first.left < second.left, !rtl);
      final center = size.center(Offset.zero);
      final a = await t.startGesture(center - const Offset(50, 0));
      final b = await t.startGesture(center + const Offset(50, 0));
      await t.pump();
      await a.moveBy(const Offset(-45, 20));
      await b.moveBy(const Offset(55, 20));
      await t.pump();
      for (final (i, old) in [(1, first), (2, second)]) {
        final expected =
            center + const Offset(5, 20) + (old.topLeft - center) * 2;
        expect(page(i).width, closeTo(old.width * 2, .01));
        expect((page(i).topLeft - expected).distance, lessThan(.1));
        expect(page(i).overlaps(Offset.zero & size), isTrue);
      }
      final left = page(1).left;
      for (final image in t.widgetList<ReaderImage>(find.byType(ReaderImage))) {
        expect(image.decodeWidth, closeTo(first.width, .01));
      }
      await b.up();
      await a.moveBy(const Offset(-80, 0));
      await t.pump();
      expect(page(1).left, closeTo(left - 80, .1));
      expect(
        page(2).center.dx - page(1).center.dx,
        closeTo((second.center.dx - first.center.dx) * 2, .1),
      );
      await a.up();
      await t.pumpAndSettle();
      final panned = page(1);
      for (final image in t.widgetList<ReaderImage>(find.byType(ReaderImage))) {
        expect(image.decodeWidth, isNull);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.keyT);
      await t.pumpAndSettle();
      expect(page(1), panned);
      await t.sendKeyEvent(LogicalKeyboardKey.digit0);
      await t.pumpAndSettle();
      expect(page(1), first);
      expect(page(2), second);
      final focus = second.center;
      await t.tapAt(focus);
      await t.pump(const Duration(milliseconds: 80));
      await t.tapAt(focus);
      await t.pumpAndSettle();
      expect(page(1).width, closeTo(first.width * 2, .01));
      expect((page(2).center - focus).distance, lessThan(.1));
      await t.sendKeyEvent(LogicalKeyboardKey.digit0);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      expect(page(3).left < page(4).left, !rtl);
      expect(find.byKey(const ValueKey(1)), findsNothing);
      for (int j = 0; j < 5; ++j) {
        await t.sendKeyEvent(LogicalKeyboardKey.equal);
      }
      await t.pumpAndSettle();
      await t.dragFrom(center, Offset(rtl ? 700 : -700, 0));
      await t.pumpAndSettle();
      expect(page(3).overlaps(Offset.zero & size), isFalse);
      expect(page(4).overlaps(Offset.zero & size), isTrue);
      t.view.physicalSize = const Size(600, 900);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey(3)), findsNothing);
      expect(page(4).overlaps(const Rect.fromLTWH(0, 0, 600, 900)), isTrue);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('pinch keeps the original page pixel under a moving midpoint', (
    t,
  ) async {
    await openManga(t, const Size(390, 844));
    final page = find.byKey(const ValueKey(1));
    const start = Offset(155, 374);
    final before = t.getRect(page);
    final relative = start - before.topLeft;
    final a = await t.startGesture(start - const Offset(40, 0));
    final b = await t.startGesture(start + const Offset(40, 0));
    await t.pump();
    await a.moveBy(const Offset(-10, 29));
    await t.pump();
    await b.moveBy(const Offset(70, 29));
    await t.pumpAndSettle();
    void verify(Offset midpoint) {
      final after = t.getRect(page);
      final pixel = after.topLeft + relative * (after.width / before.width);
      expect((pixel - midpoint).distance, lessThan(1));
    }

    verify(start + const Offset(30, 29));
    // Translate both fingers without another change in scale.
    await a.moveBy(const Offset(-15, -36));
    await b.moveBy(const Offset(-15, -36));
    await t.pumpAndSettle();
    verify(start + const Offset(15, -7));
    await a.up();
    await b.moveBy(const Offset(32, -24));
    await t.pumpAndSettle();
    verify(start + const Offset(47, -31));
    await b.up();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('page swipes respect direction, cancellation and drag distance', (
    t,
  ) async {
    await openManga(t, const Size(440, 956), rtl: false, bytes: pageBytes());
    const center = Offset(220, 478);
    int page() => t.widget<ReaderImage>(find.byType(ReaderImage)).index;
    final cancelled = await t.startGesture(center);
    await cancelled.moveBy(const Offset(-160, 0));
    await cancelled.cancel();
    await t.pumpAndSettle();
    expect(page(), 1);
    await t.dragFrom(center, const Offset(-30, 0));
    await t.pumpAndSettle();
    expect(page(), 1);
    // A quick reversal wins over the longer initial drag.
    final reversed = await t.startGesture(center);
    await reversed.moveBy(const Offset(-170, 0));
    for (var ms = 150; ms <= 210; ms += 10) {
      await reversed.moveBy(
        const Offset(10, 0),
        timeStamp: Duration(milliseconds: ms),
      );
    }
    await reversed.up(timeStamp: const Duration(milliseconds: 210));
    await t.pumpAndSettle();
    expect(page(), 0);
    await t.dragFrom(center, const Offset(-150, 0));
    await t.pumpAndSettle();
    expect(page(), 1);
    for (var i = 0; i < ReadingMode.verticalPage.index; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pumpAndSettle();
    }
    final before = page();
    await t.dragFrom(center, const Offset(0, 150));
    await t.pumpAndSettle();
    expect(page(), before - 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'glide distance stays short on either axis and diagonal zoomed pans',
    (t) async {
      await openManga(t, const Size(440, 956), count: 8, bytes: pageBytes());
      const center = Offset(220, 478);
      Offset position() {
        final axes = t.widgetList<SingleChildScrollView>(
          find.byType(SingleChildScrollView),
        );
        double offset(Axis axis) => axes
            .singleWhere((w) => w.scrollDirection == axis)
            .controller!
            .offset;
        return Offset(offset(Axis.horizontal), offset(Axis.vertical));
      }

      Future<Offset> glide(Offset drag) async {
        await t.flingFrom(center, drag, 1000);
        final release = position();
        await t.pumpAndSettle();
        return position() - release;
      }

      await t.tapAt(center);
      await t.pump(const Duration(milliseconds: 80));
      await t.tapAt(center);
      await t.pumpAndSettle();
      final x = await glide(const Offset(100, 0));
      final y = await glide(const Offset(0, 100));
      final diagonal = await glide(const Offset(-60, -80));
      expect(-x.dx, inInclusiveRange(75, 100));
      expect(-y.dy, closeTo(-x.dx, 3));
      expect(diagonal.distance, closeTo(x.distance, 4));
      expect(diagonal.dx / diagonal.dy, closeTo(.75, .05));

      await t.sendKeyEvent(LogicalKeyboardKey.digit0);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pumpAndSettle();
      for (var i = 0; i < ReadingMode.vertical.index; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.keyM);
        await t.pumpAndSettle();
      }
      final vertical = await glide(const Offset(0, -100));
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pumpAndSettle();
      final rtl = await glide(const Offset(100, 0));
      expect(vertical.dy, inInclusiveRange(105, 130));
      expect(rtl.dx, closeTo(vertical.dy, 3));
      await t.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  for (final horizontal in [false, true]) {
    testWidgets(
      'zoomed touch drag follows both axes and turns without lifting, horizontal RTL=$horizontal',
      (t) async {
        await openManga(t, const Size(390, 844));
        if (horizontal) {
          for (var i = 0; i < ReadingMode.horizontal.index; i++) {
            await t.sendKeyEvent(LogicalKeyboardKey.keyM);
            await t.pumpAndSettle();
          }
        }
        const center = Offset(195, 422);
        await t.tapAt(center);
        await t.pump(const Duration(milliseconds: 80));
        await t.tapAt(center);
        await t.pumpAndSettle();
        final page = find.byKey(const ValueKey(1));
        final start = t.getTopLeft(page);
        final finger = await t.startGesture(center);
        var movement = Offset.zero;
        for (final delta in const [
          Offset(-60, -40),
          Offset(0, 65),
          Offset(100, 0),
          Offset(-25, -50),
        ]) {
          await finger.moveBy(delta);
          await t.pump();
          movement += delta;
          expect((t.getTopLeft(page) - start - movement).distance, lessThan(1));
        }
        await finger.up();
        await t.pumpAndSettle();
        expect(find.text('2 / 3'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  test('webtoon preserves aspect ratio and the same point after a resize', () {
    final model = ReaderSessionController(
      4,
      ReaderPreferences(),
      const ReaderDocument(),
      2,
    );
    model.measure(2, const Size(690, 14300));
    expect(model.mode, ReadingMode.webtoon);
    for (final width in [390.0, 844.0, 1100.0]) {
      model.layoutImages(Size(width, 740), false);
      final page = model.rects[2];
      expect(page.width, width.clamp(0, 960));
      expect(page.height, closeTo(page.width * 14300 / 690, .01));
      expect(model.rects[1].bottom, closeTo(page.top, .01));
      expect(model.at(page.top + .75 * page.height, false), 2);
      expect(model.at(page.bottom + 1, false), 3);
    }
  });
  test('RTL spreads isolate cover and landscape artwork and flip order', () {
    final prefs = ReaderPreferences()
      ..[ReaderOption.mode] = ReadingMode.spread.index;
    final model = ReaderSessionController(6, prefs, const ReaderDocument(), 1);
    model.measure(3, const Size(1456, 1161));
    expect(model.group(0, 1000), [0]);
    expect(model.group(1, 1000), [1, 2]);
    expect(model.group(3, 1000), [3]);
    expect(model.group(4, 1000), [4, 5]);
    expect(model.group(2, 390), [2]);
    model.layoutImages(const Size(1200, 800), true);
    expect(model.rects[1].left, greaterThan(model.rects[2].left));
    prefs[ReaderOption.mode] = ReadingMode.horizontal.index;
    model.layoutImages(const Size(600, 700), true);
    expect(model.at(10, true), 0);
    expect(model.at(540, true), 1);
    model.layoutImages(const Size(600, 700), false);
    expect(model.at(540, false), 1);
  });
  test(
    'lookahead follows real turns, including cover, wide pages and the last odd page',
    () {
      final prefs = ReaderPreferences()
        ..[ReaderOption.mode] = ReadingMode.spread.index;
      final model = ReaderSessionController(7, prefs, const ReaderDocument(), 0)
        ..measure(3, const Size(1456, 1161));
      for (final (page, next) in [
        (0, [1, 2]),
        (1, [3]),
        (2, [3]),
        (3, [4, 5]),
        (4, [6]),
        (6, <int>[]),
      ]) {
        model.index = page;
        model.layoutImages(const Size(900, 600), true);
        expect(model.nextImages, next);
      }
      model.index = 0;
      model.layoutImages(const Size(390, 800), false);
      expect(model.nextImages, [1]);
    },
  );

  testWidgets('large spread pages stay painted while sharper tiles load', (
    t,
  ) async {
    final bytes = pageBytes();
    final resources = _DelayedTiles();
    addTearDown(resources.dispose);
    resources.dimensions[1] = const Size(1800, 4600);
    final painted = <int?>[];
    Widget page(double width) => MediaQuery(
      data: const MediaQueryData(devicePixelRatio: 1),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: ReaderImage(
          index: 1,
          bytes: bytes,
          resources: resources,
          spreadWidth: 220,
          decodeWidth: width,
          visible: const Rect.fromLTWH(0, 0, 320, 480),
          rendered: painted.add,
          error: () => const SizedBox.shrink(),
          label: 'Page 2',
        ),
      ),
    );
    Future<void> waitUntilPainted() async {
      for (var i = 0; i < 70 && painted.isEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(painted, isNotEmpty);
    }

    await t.pumpWidget(page(220));
    await waitUntilPainted();
    expect(t.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    painted.clear();
    await t.pumpWidget(page(1800));
    await t.pump();
    expect(t.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(painted, isEmpty);
    resources.gate.complete(bytes);
    await waitUntilPainted();
    expect(painted, contains(0));
    await t.pumpWidget(const SizedBox());
  });

  test('read dimensions from headers without a full decode', () {
    final bytes = Uint8List.fromList([
      255,
      216,
      255,
      224,
      0,
      4,
      0,
      0,
      255,
      192,
      0,
      17,
      8,
      55,
      220,
      2,
      178,
    ]);
    expect(readerImageSize(bytes), const Size(690, 14300));
    for (int i = 0; i < bytes.length; i++) {
      expect(readerImageSize(Uint8List.sublistView(bytes, 0, i)), isNull);
    }
    expect(readerImageSize(Uint8List(32)), isNull);
  });
  test(
    'resource requests are coalesced, stale results cancelled, bad reads retried',
    () async {
      final loads = <int>[], seen = <int>[];
      final gate = Completer<Uint8List>();
      final header = Uint8List.fromList([71, 73, 70, 56, 57, 97, 10, 0, 10, 0]);
      final manager = ReaderResourceManager(
        (i, t) async {
          loads.add(i);
          if (i == 0) return gate.future;
          if (i == 2 && loads.where((e) => e == 2).length == 1) {
            throw StateError('offline');
          }
          return header;
        },
        (i, _) => seen.add(i),
        budget: 12,
      );
      addTearDown(manager.dispose);
      final a = manager.request(0);
      expect(identical(a, manager.request(0)), isTrue);
      manager.retain({1});
      gate.complete(header);
      await expectLater(a, throwsA(isA<AddonException>()));
      await manager.request(1);
      await manager.request(1);
      await expectLater(manager.request(2), throwsStateError);
      await manager.request(2);
      expect(loads, [0, 1, 2, 2]);
      expect(seen, [1, 2]);
      expect(manager.cache.keys, [2]);
    },
  );
  test(
    'inert novel structure, block relocation and legacy section migration',
    () {
      final blocks = parseNovel(
        '<h2>章</h2><p id="n">Мир <b>世界</b> <a href="#x">1</a></p>'
        '<script>run()</script><iframe src="unsafe"></iframe><img src="bad"><aside id="x">Note</aside>',
        (_) => null,
      );
      expect(blocks.map((b) => b.text), ['章', 'Мир 世界 1', 'Note']);
      expect(blocks[1].runs[1].bold, true);
      expect(blocks[1].runs.last.target, 'x');
      final mark = ReaderPosition(
        1,
        character: 5,
        contextHash: blocks[1].fingerprint,
      );
      final doc = ReaderDocument(blocks: [NovelBlock.plain('New'), ...blocks]);
      expect(doc.restore(ReaderPosition.parse(mark.json())!, 4), 2);
      expect(legacySections(['a' * 1500, 'b' * 30, 'c' * 100]), [0, 0, 1]);
      expect(ReaderPosition.parse({...mark.json(), 'x': double.nan}), isNull);
      expect(ReaderPosition.parse({...mark.json(), 'h': 'raw text'}), isNull);
    },
  );
  test('key assignments survive a restart and conflicts are excluded', () {
    final bindings = ReaderBindings();
    expect(bindings.assign(ReaderAction.next, 'G'), false);
    expect(bindings.assign(ReaderAction.next, 'Meta+K'), true);
    bindings.remove(ReaderAction.jump, 'G');
    bindings.assign(ReaderAction.next, 'G');
    final restored = ReaderBindings()..restore(bindings.save());
    expect(restored.lookup('G'), ReaderAction.next);
    restored.reset(ReaderAction.jump);
    expect(restored.lookup('G'), ReaderAction.jump);
    restored.reset();
    expect(restored.lookup('Meta+K'), isNull);
  });
  testWidgets(
    'pagination has increasing line starts, independent of image mode',
    (t) async {
      final prefs = ReaderPreferences()
        ..[ReaderOption.paged] = 1
        ..[ReaderOption.mode] = 3;
      final blocks = List.generate(40, (i) => NovelBlock.plain('第$i章 読書 NaN'));
      final l = NovelLayout(
        blocks,
        prefs,
        const Size(340, 500),
        const TextStyle(),
        TextScaler.noScaling,
        const Locale('ja'),
        Colors.blue,
        (_) {},
        '',
      );
      addTearDown(l.dispose);
      expect(l.stops.length, greaterThan(2));
      for (var i = 1; i < l.stops.length; i++) {
        expect(l.page(l.stops[i]), i);
        expect(l.stops[i], greaterThan(l.stops[i - 1]));
      }
      final s = ReaderSessionController(
        blocks.length,
        prefs,
        ReaderDocument(blocks: blocks),
        0,
      );
      expect(s.horizontal, false);
    },
  );
  testWidgets(
    'tapping a footnote opens its text without leaving the current paragraph',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final blocks = parseNovel(
        '<p><a href="#n">Note</a> in a chapter</p><aside id="n">Explanation</aside>',
        (_) => null,
      );
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: AddonPageReader(
            title: 'Notes',
            count: blocks.length,
            rtl: false,
            asText: true,
            initialPage: 0,
            document: ReaderDocument(blocks: blocks),
            read: (_) async => throw StateError('No image'),
            onPage: (_) async {},
          ),
        ),
      );
      await t.pumpAndSettle();
      final paragraph = find.byType(SelectableText).first;
      final rect = t.getRect(paragraph);
      await t.tapAt(rect.centerLeft + const Offset(10, 0));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Explanation'),
        ),
        findsOneWidget,
      );
      await t.tap(find.text('Close'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  test('queue caps downloads and skips queued work after a jump', () async {
    final gate = Completer<void>();
    final loads = <int>[];
    final manager = ReaderResourceManager(
      (i, token) async {
        loads.add(i);
        await gate.future;
        return Uint8List.fromList([71, 73, 70, 56, 57, 97, 10, 0, 10, 0]);
      },
      (_, _) {},
      parallel: 2,
    );
    addTearDown(manager.dispose);
    final requests = List.generate(8, manager.request);
    expect(loads, [0, 1]);
    manager.retain({7});
    gate.complete();
    for (final task in requests.take(7)) {
      await expectLater(task, throwsA(isA<AddonException>()));
    }
    await requests.last;
    expect(loads, [0, 1, 7]);
    manager.trim();
    expect(manager.cache, isEmpty);
  });

  testWidgets(
    'auto scroll pauses on input and does not resume after backgrounding',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final blocks = List.generate(90, (i) => NovelBlock.plain('Chapter $i'));
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: ReaderHost(
            child: AddonPageReader(
              title: 'Autoscroll',
              count: blocks.length,
              rtl: false,
              asText: true,
              initialPage: 0,
              document: ReaderDocument(blocks: blocks),
              read: (_) async => throw StateError('No image'),
              onPage: (_) async {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      double offset() => t
          .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .firstWhere((v) => v.scrollDirection == Axis.vertical)
          .controller!
          .offset;
      await t.sendKeyEvent(LogicalKeyboardKey.keyA);
      for (int i = 0; i < 50; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(offset(), closeTo(35, 2));
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
        await t.pump();
      }
      final stopped = offset();
      await t.pump(const Duration(milliseconds: 400));
      expect(offset(), stopped);
      await t.sendKeyEvent(LogicalKeyboardKey.keyA);
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      expect(offset(), greaterThan(stopped));
      final gesture = await t.startGesture(const Offset(130, 140));
      await t.pump();
      final paused = offset();
      await t.pump(const Duration(milliseconds: 250));
      expect(offset(), paused);
      await gesture.cancel();
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a gamepad can open the controls and return to reading', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [_Strings()],
        home: AddonPageReader(
          title: 'D-pad',
          count: 1,
          rtl: false,
          asText: true,
          initialPage: 0,
          read: (_) async => Uint8List.fromList([65]),
          onPage: (_) async {},
        ),
      ),
    );
    await t.pumpAndSettle();
    // The browser keyCode map has no gamepad keys. Exercise Flutter's focus
    // callback directly with the same logical events that a controller emits.
    final focus = FocusManager.instance.primaryFocus!;
    void press(LogicalKeyboardKey key, PhysicalKeyboardKey physical) {
      final event = KeyDownEvent(
        physicalKey: physical,
        logicalKey: key,
        timeStamp: Duration.zero,
      );
      expect(focus.onKeyEvent!(focus, event), KeyEventResult.handled);
    }

    press(LogicalKeyboardKey.gameButtonA, PhysicalKeyboardKey.gameButtonA);
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Reader settings');
    press(LogicalKeyboardKey.gameButtonB, PhysicalKeyboardKey.gameButtonB);
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Reader');
    await t.pumpWidget(const SizedBox());
  });
  for (final size in [
    const Size(320, 568),
    const Size(390, 844),
    const Size(844, 390),
    const Size(1100, 740),
  ]) {
    testWidgets(
      'novel at $size advances, searches and never auto-finishes on End',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final blocks = List.generate(
          34,
          (n) => NovelBlock.plain('Chapter $n — NaN'),
        );
        final seen = <int>[];
        int finished = 0;
        await t.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [_Strings()],
            home: AddonPageReader(
              title: 'Volume 2',
              asText: true,
              rtl: false,
              count: blocks.length,
              read: (_) async => throw StateError('no image'),
              initialPage: 0,
              onPage: (i) async {
                seen.add(i);
              },
              previousChapter: ({entry = ReaderChapterEntry.resume}) {},
              nextChapter: ({entry = ReaderChapterEntry.resume}) {},
              document: ReaderDocument(blocks: blocks),
              autoFinish: true,
              onFinish: (_) async {
                finished++;
                return true;
              },
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(seen, [0]);
        expect(find.byTooltip('Fullscreen'), findsOneWidget);
        expect(find.text('0%'), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await t.pumpAndSettle();
        expect(seen.last, greaterThan(0));
        await t.sendKeyEvent(LogicalKeyboardKey.end);
        await t.pumpAndSettle();
        await t.pump(const Duration(seconds: 1));
        expect(finished, 0);
        await t.sendKeyEvent(LogicalKeyboardKey.keyS);
        await t.pumpAndSettle();
        expect(find.text('Reader settings'), findsOneWidget);
        await t.tap(find.text('Search'));
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), 'Chapter 12');
        await t.pumpAndSettle();
        await t.tap(find.textContaining('Chapter 12').last);
        await t.pumpAndSettle();
        expect(seen.last, 12);
        expect(finished, 0);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
}
