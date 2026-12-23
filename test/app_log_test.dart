import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/constants/app_constants.dart';
import 'package:mirushin/core/diagnostics/app_log.dart';
import 'package:mirushin/core/diagnostics/app_log_file_io.dart';
import 'package:mirushin/features/settings/presentation/app_log_page.dart';

Future<void> openPage(
  WidgetTester tester,
  String language,
  AppLog log, [
  void Function(String)? open,
]) async {
  await tester.runAsync(() => AppLocalizations.load(Locale(language)));
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: AppLogPage(
        log: log,
        openUrl: (url) async {
          open?.call(url);
          return true;
        },
      ),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

void main() {
  test('private data never enters the log', () {
    final secret = 'ab12' * 9;
    final cases = {
      'HlsProxy playlist FAIL https://host.example/a/b?token=1 (403)':
          'HlsProxy playlist FAIL [link] (403)',
      'opened magnet:?xt=urn:btih:abc': 'opened [link]',
      'Authorization: Bearer $secret': 'Authorization: [hidden] [hidden]',
      'access_token=$secret&x=1': 'access_token=[hidden]&x=1',
      '{"refresh_token":"$secret"}': '{"refresh_token":"[hidden]"}',
      'user me.name+1@mail.example signed in': 'user [e-mail] signed in',
      'relay 192.168.1.20 refused': 'relay [address] refused',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(AppLog.clean(key), value);
    }
    // The name of the computer's user is in every path of the home folder.
    for (final (folder, slash) in [
      ('/Users', '/'),
      ('/home', '/'),
      (r'C:\Users', r'\'),
    ]) {
      expect(
        AppLog.clean([folder, 'anna', 'x.db'].join(slash)),
        [folder, '[user]', 'x.db'].join(slash),
      );
    }
    // What a developer needs must remain.
    for (final text in [
      'Playback fallback: fvp / proxy failed; trying mpv / direct.',
      'state: loading code: challenge_canceled status 403 v3.3.19+219',
      '#1 _PlayerState.build (package:mirushin/player_page.dart:812:9)',
    ]) {
      expect(AppLog.clean(text), text);
    }
    expect(AppLog.clean('a' * 9000).length, lessThan(4100));
  });

  test('keeps a bounded log and folds repeated lines', () {
    final log = AppLog(capacity: 3);
    log
      ..add('Player opened')
      ..add('Search failed')
      ..add('Search failed')
      ..error(StateError('broken'), StackTrace.fromString('#0 a\n#1 b'))
      ..add('  ');
    expect(log.entries.map((e) => e.level), [
      AppLogLevel.info,
      AppLogLevel.warning,
      AppLogLevel.error,
    ]);
    expect(log.entries[1].repeats, 2);
    expect(log.entries.last.message, 'Bad state: broken\n#0 a\n#1 b');
    log.add('Next');
    expect(log.entries.length, 3);
    expect(log.entries.first.message, 'Search failed');

    final again = AppLogEntry.parse(log.entries.join('\n'));
    expect(again.map((e) => '$e'), log.entries.map((e) => '$e'));
  });

  test('prints reach the log once and still reach the console', () {
    final original = debugPrint;
    final printed = <String?>[];
    debugPrint = (message, {wrapWidth}) => printed.add(message);
    addTearDown(() => debugPrint = original);
    final log = AppLog()..capturePrints();
    debugPrint('one');
    log.muted(() => debugPrint('two'));
    expect(printed, ['one', 'two']);
    expect(log.entries.single.message, 'one');

    debugPrint('VideoOutput.Resize');
    debugPrint('{rect: {top: 0.0, left: 0.0}, id: 0, handle: 1}');
    debugPrint('[DEBUG] load: S1E4');
    expect(log.entries.last.message, 'load: S1E4');
    expect(log.entries, hasLength(2));
  });

  test('the next launch can read what a crash left behind', () async {
    final folder = Directory.systemTemp.createTempSync('mirushin_log');
    addTearDown(() => folder.deleteSync(recursive: true));

    final first = AppLog()..add('before the file is ready');
    await first.openFile(await openAppLogFile(folder));
    first.error('native player lost', StackTrace.fromString('#0 frame'));
    expect(first.previous, isEmpty);

    final second = AppLog();
    await second.openFile(await openAppLogFile(folder));
    expect(second.previous.map((e) => e.message), [
      'before the file is ready',
      'native player lost\n#0 frame',
    ]);
    second.clear();
    expect(second.previous, isEmpty);
    expect(folder.listSync(), isEmpty);
  });

  test('a long session does not grow the file without end', () async {
    final folder = Directory.systemTemp.createTempSync('mirushin_log');
    addTearDown(() => folder.deleteSync(recursive: true));
    final log = AppLog(capacity: 20);
    await log.openFile(await openAppLogFile(folder));
    for (var i = 0; i < 400; i++) {
      log.add('$i ${'long text ' * 300}');
    }
    final size = File('${folder.path}/current.log').lengthSync();
    expect(size, lessThan(700 * 1024));
    final next = AppLog();
    await next.openFile(await openAppLogFile(folder));
    expect(next.previous.last.message, startsWith('399 '));
  });

  for (final language in ['en', 'ru', 'ja']) {
    testWidgets('the page copies a report on a small phone ($language)', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(320, 640)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AppConstants.appVersion = '9.9.9';
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      final log = AppLog()
        ..previous = AppLogEntry.parse(
          '2026-12-23 10:00:00.000 E Lost in the last launch',
        )
        ..add('Opened the player')
        ..error(StateError('No decoder'), StackTrace.fromString('#0 a\n' * 9));
      final opened = <String>[];
      final l10n = (await tester.runAsync(
        () => AppLocalizations.load(Locale(language)),
      ))!;
      await openPage(tester, language, log, opened.add);
      Finder line(String text) => find.textContaining(text, findRichText: true);

      expect(line('Opened the player'), findsOneWidget);
      await tester.tap(find.text(l10n.t('Copy')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.t('Copied')), findsOneWidget);
      expect(clipboard, startsWith('MiruShin 9.9.9 · '));
      expect(clipboard, contains('Opened the player'));
      expect(clipboard, contains('Bad state: No decoder'));

      await tester.tap(find.text(l10n.t('Problems only')));
      await tester.pumpAndSettle();
      expect(line('Opened the player'), findsNothing);
      expect(line('No decoder'), findsOneWidget);

      await tester.tap(find.text(l10n.t('Last launch')));
      await tester.pumpAndSettle();
      expect(line('Lost in the last launch'), findsOneWidget);

      await tester.tap(find.text(l10n.t('Report a bug')));
      await tester.pumpAndSettle();
      expect(clipboard, contains('Lost in the last launch'));
      final report = Uri.parse(opened.single);
      expect(report.host, 'github.com');
      expect(report.path, '/emp0ry/MiruShin/issues/new');
      expect(opened.single, isNot(contains('Lost')));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(l10n.t('Copy')), findsOneWidget);
    });
  }

  testWidgets('new lines wait while older ones are read', (tester) async {
    final log = AppLog();
    for (var i = 0; i < 200; i++) {
      log.add('line $i');
    }
    await openPage(tester, 'en', log);
    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pump();
    log.add('fresh line');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('fresh line', findRichText: true), findsNothing);
    await tester.tap(find.byIcon(Icons.arrow_downward_rounded));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('fresh line', findRichText: true),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);
  });
}
