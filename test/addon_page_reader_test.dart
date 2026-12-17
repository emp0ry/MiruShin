import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/addons/presentation/addon_page_reader.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
      final bytes = await t.runAsync(() async {
        final rec = ui.PictureRecorder();
        Canvas(rec).drawColor(Colors.green, BlendMode.src);
        final picture = rec.endRecording();
        final bitmap = await picture.toImage(10, 10);
        picture.dispose();
        final data = await bitmap.toByteData(format: ui.ImageByteFormat.png);
        bitmap.dispose();
        return data!.buffer.asUint8List();
      });
      final seen = <int>[];
      final requests = <int>[];
      var fail = true;
      var finished = 0;
      Future<void> waitFor(int n) async {
        for (int i = 0; i < 70 && seen.length < n; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump(const Duration(milliseconds: 20));
        }
        await t.pump();
        expect(seen.length, n);
      }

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
            return bytes!;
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
}
