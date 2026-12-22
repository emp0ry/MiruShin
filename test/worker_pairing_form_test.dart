import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/security/worker_pairing_file.dart';
import 'package:mirushin/core/widgets/worker_pairing_form.dart';

import 'support/library_test_labels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const address = 'https://relay.example';
  final key = List.generate(64, (i) => (i % 16).toRadixString(16)).join();
  final relay = 'Worker address\n$address\n\nPairing key\n$key\n';
  Future<WorkerPairingFile> read(
    String text, {
    WorkerKind kind = WorkerKind.party,
  }) => WorkerPairingFile.read(
    XFile.fromData(Uint8List.fromList(utf8.encode(text)), name: 'setup.txt'),
    kind: kind,
  );

  test('all setup formats extract only the two labelled values', () async {
    final party = await read(relay);
    expect(party.address, address);
    expect(party.key, key);
    final file =
        '\uFEFFMiruShin Legacy Web\r\n\r\nWorker Address\r\n$address\r\n'
        'Pairing Key\r\n$key\r\n\r\nInstructions\r\nhttps://other.example/';
    final legacyJs = await read(file, kind: WorkerKind.legacyWeb);
    expect(legacyJs.address, address);
    expect(legacyJs.key, key);
    // Files saved before the feature was renamed.
    final oldFile = file.replaceFirst('Legacy Web', 'Sora Web');
    expect((await read(oldFile, kind: WorkerKind.legacyWeb)).key, key);
    await expectLater(
      read(oldFile, kind: WorkerKind.push),
      throwsFormatException,
    );
    final pushFile = 'MiruShin Web Push\n$relay';
    final push = await read(pushFile, kind: WorkerKind.push);
    expect(push.address, address);
    expect(push.key, key);
    await expectLater(
      read(pushFile, kind: WorkerKind.legacyWeb),
      throwsFormatException,
    );
    await expectLater(read(pushFile), throwsFormatException);
    await expectLater(read(file, kind: WorkerKind.push), throwsFormatException);
    await expectLater(read(file), throwsFormatException);
    await expectLater(
      read('MiruShin Watch with Friends\n$relay', kind: WorkerKind.legacyWeb),
      throwsFormatException,
    );
  });

  test('ambiguous, invalid and oversized files are rejected', () async {
    for (final text in [
      '$relay$relay',
      '$relay\nPairing Key',
      'Worker address\n$address',
      relay.replaceFirst(key, 'invalid'),
      relay.replaceFirst('https:', 'http:'),
      relay.replaceFirst('relay.', 'user@relay.'),
      relay.replaceFirst(address, '$address?key=private'),
      relay.replaceFirst(address, '$address#private'),
      relay.padRight(17000),
    ]) {
      await expectLater(read(text), throwsFormatException);
    }
    await expectLater(
      read(
        relay.replaceFirst(address, '$address/path'),
        kind: WorkerKind.legacyWeb,
      ),
      throwsFormatException,
    );
  });

  for (final kind in WorkerKind.values) {
    testWidgets(
      'saved key never enters an editor, test and cancel preserve it ($kind)',
      (tester) async {
        var connected = false;
        final calls = <(String, String)>[];
        String? notice;
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              LibraryTestLabels(),
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  final form = WorkerPairingForm(
                    kind: kind,
                    connected: connected,
                    address: connected ? address : null,
                    busy: false,
                    guide: const Text('Guide'),
                    onNotice: (text, {error = false}) => notice = text,
                    onConnect: (url, value) async {
                      calls.add((url, value));
                      if (value.isNotEmpty && value != key) return false;
                      setState(() => connected = true);
                      return true;
                    },
                    onDisconnect: () => setState(() => connected = false),
                  );
                  if (kind != WorkerKind.party) {
                    return AlertDialog(
                      scrollable: true,
                      content: SizedBox(width: 300, child: form),
                    );
                  }
                  return SingleChildScrollView(
                    key: const PageStorageKey('settings-playback'),
                    child: Column(
                      children: [const SizedBox(height: 600), form],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          final finder = find.text(label);
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        expect(find.text('Import pairing file'), findsOneWidget);
        await tester.enterText(find.byType(TextField).first, address);
        await tester.enterText(find.byType(TextField).last, key);
        expect(
          tester.widget<TextField>(find.byType(TextField).last).obscureText,
          isTrue,
        );
        await tap('Test and connect');
        expect(calls.single, (address, key));
        expect(find.text('Pairing key saved on this device.'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.text(key), findsNothing);
        await tap('Test connection');
        expect(calls.last, (address, ''));
        await tap('Change connection');
        expect(
          tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!
              .text,
          isEmpty,
        );
        await tap('Test and connect');
        expect(notice, contains('64-character'));
        expect(calls, hasLength(2));
        await tester.enterText(find.byType(TextField).last, 'wrong');
        await tap('Test and connect');
        expect(connected, isTrue);
        await tap('Cancel');
        expect(find.text('Pairing key saved on this device.'), findsOneWidget);
        await tap('Disconnect');
        expect(find.text('Pairing key saved on this device.'), findsNothing);
        expect(find.text('Import pairing file'), findsOneWidget);
        // A MiruShin ID restore must also replace an unfinished draft.
        await tester.enterText(find.byType(TextField).last, 'pending');
        update(() => connected = true);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
