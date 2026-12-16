import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/watch/presentation/direct_playback_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final locale in AppLocalizations.supportedLocales) {
      await AppLocalizations.load(locale);
    }
  });

  for (final (locale, tab, always, cancel) in [
    ('en', 'Allow in this tab', 'Always allow', 'Cancel'),
    ('ru', 'Разрешить в этой вкладке', 'Разрешать всегда', 'Отмена'),
    ('ja', 'このタブで許可', '常に許可', 'キャンセル'),
  ]) {
    testWidgets(
      'Direct playback permission is explicit and compact ($locale)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1680, 960);
        addTearDown(tester.view.reset);
        final choices = <DirectPlaybackPermission?>[];
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(locale),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async => choices.add(
                    await showDirectPlaybackDialog(
                      context,
                      addon: 'Demo',
                      host: 'video.example.org',
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> tap(Finder target) async {
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        final checkbox = find.byType(CheckboxListTile);
        await tap(find.text('Open'));
        expect(tester.getSize(checkbox).width, lessThanOrEqualTo(416));
        expect(find.textContaining('video.example.org'), findsOneWidget);
        expect(find.textContaining('Demo'), findsOneWidget);
        await tap(find.text(tab));
        expect(choices, [DirectPlaybackPermission.tab]);

        tester.view.physicalSize = const Size(320, 620);
        await tester.pumpAndSettle();
        await tap(find.text('Open'));
        await tap(checkbox);
        await tap(find.text(always));
        expect(choices.last, DirectPlaybackPermission.always);
        await tap(find.text('Open'));
        expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
        await tap(checkbox);
        await tap(find.text(cancel));
        expect(choices.last, isNull);
      },
    );
  }
}
