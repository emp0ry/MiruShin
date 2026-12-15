import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/settings/presentation/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale("en")));
  for (final width in [320, 780, 1200]) {
    testWidgets('Drive operations at $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 450);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      int starts = 0, stops = 0;
      Future<void> render(bool active, bool canCancel) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: GoogleDriveAccountCard(
                  account: null,
                  status: 'Connected',
                  syncing: active,
                  syncStage: null,
                  progress: 0.4,
                  transferredBytes: 0,
                  totalBytes: 0,
                  processedItems: 4,
                  totalItems: 10,
                  driveUsageBytes: null,
                  cloudEntryCount: null,
                  busy: false,
                  onSync: () => starts++,
                  onCancel: canCancel ? () => stops++ : null,
                  onDisconnect: () {},
                  onDeleteCloudData: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
      }

      final start = find.text('Sync now'), stop = find.text('Cancel sync');
      await render(true, true);
      if (width >= 780) {
        expect(
          tester.getCenter(stop).dy,
          closeTo(tester.getCenter(start).dy, 2),
        );
      }
      await tester.tap(start);
      await tester.tap(stop);
      expect(starts, 0);
      expect(stops, 1);
      await render(true, false);
      expect(stop, findsNothing);
      await render(false, false);
      expect(stop, findsNothing);
      await tester.tap(start);
      expect(starts, 1);
    });
  }
}
