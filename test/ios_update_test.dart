@TestOn('vm')
library;

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/constants/app_constants.dart';
import 'package:mirushin/features/settings/application/ios_updates.dart';
import 'package:mirushin/features/settings/application/update_checker_provider.dart';
import 'package:mirushin/features/settings/data/ios_update_installer.dart';
import 'package:mirushin/features/settings/data/ios_update_installer_io.dart';
import 'package:mirushin/features/settings/domain/ios_update_models.dart';
import 'package:mirushin/features/settings/presentation/settings_page.dart';
import 'package:mirushin/features/settings/presentation/startup_update_popup.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

const _tag = 'v3.3.42+250';
const _name = 'MiruShin-ios-v3.3.42.ipa';
const _url =
    'https://github.com/emp0ry/MiruShin/releases/download/$_tag/$_name';
const _side = IosDetection(
  os: '18.6',
  evidence: {'sideStore', 'renamed'},
  available: {'sidestore', 'livecontainer'},
);

class _Installer implements IosUpdateInstaller {
  _Installer({this.independent = true, this.detection = _side});
  @override
  final bool independent;
  IosDetection detection;
  int probes = 0;
  int cleared = 0;
  bool openResult = true;
  bool shared = false;
  bool pause = false;
  Uri? uri;
  @override
  Future<IosDetection> detect() async {
    probes++;
    return detection;
  }

  @override
  Future<bool> open(Uri url) async {
    uri = url;
    return openResult;
  }

  @override
  Future<void> clearCache() async {
    cleared++;
  }

  @override
  Future<({String path, int build})> prepare(
    UpdateInfo info,
    CancelToken cancel,
    ProgressCallback progress,
  ) async {
    progress(1, 2);
    if (pause) throw await cancel.whenCancel;
    progress(2, 2);
    return (path: _name, build: 250);
  }

  @override
  Future<bool> share(String path, Rect origin) async {
    expect(path, _name);
    expect(origin.isEmpty, isFalse);
    shared = true;
    return true;
  }
}

Map<String, dynamic> _asset() => {
  'state': 'uploaded',
  'name': _name,
  'size': 100,
  'browser_download_url': _url,
  'digest': 'sha256:${"a" * 64}',
  'label': 'MiruShin 3.3.42+250 (iOS 15.1)',
};
Future<UpdateInfo?> _release({
  String os = '18.6',
  String current = '3.3.42+249',
  Map<String, dynamic>? change,
  Map<String, dynamic>? asset,
  dynamic source,
}) => iosRelease(
  release: {
    'draft': false,
    'prerelease': false,
    'tag_name': _tag,
    'assets': [
      {..._asset(), ...?asset},
    ],
    ...?change,
  },
  current: current,
  os: os,
  readSource: () async => source,
);

class _Response implements HttpClientAdapter {
  _Response(this.bytes);
  final List<int> bytes;
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(bytes, 200);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    AppConstants.appVersion = '3.3.42+249';
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test(
    'build-only releases use artifact metadata, version and the device OS',
    () async {
      final info = (await _release())!;
      expect(info.hasUpdate, isTrue);
      expect(info.versionLabel, _tag);
      expect(selectIosUpdateAsset(info)?.downloadUrl, _url);
      for (final current in ['3.3.42+250', '3.3.42+251', '3.3.43+1']) {
        expect((await _release(current: current))!.hasUpdate, isFalse);
      }
      expect((await _release(os: '15.0'))!.iosProblem, isNotNull);
      expect((await _release(os: '15.1'))!.hasUpdate, isTrue);
      final legacy = (await _release(
        change: {'tag_name': 'v3.3.42'},
        asset: {'browser_download_url': _url.replaceFirst('+250', '')},
      ))!;
      expect(legacy.versionLabel, _tag);
      expect(legacy.hasUpdate, isTrue);
    },
  );

  test('rejects duplicate, inconsistent and unsafe assets', () async {
    for (final flag in ['draft', 'prerelease']) {
      expect(await _release(change: {flag: true}), isNull);
    }
    expect(
      (await _release(
        change: {
          'assets': [_asset(), _asset()],
        },
      ))!.hasUpdate,
      isFalse,
    );
    for (final bad in [
      {'state': 'new'},
      {'size': 0},
      {'size': 1024 * 1024 * 1024 + 1},
      {'digest': null},
      {'name': 'other.ipa'},
      {'browser_download_url': '$_url?redirect=1'},
      {
        'browser_download_url': _url.replaceFirst(
          'github.com',
          'github.com.evil',
        ),
      },
      {'label': 'MiruShin 3.3.42+249 (iOS 15.1)'},
      {'label': 'invalid'},
    ]) {
      expect(
        (await _release(asset: bad))!.iosProblem,
        isNotNull,
        reason: bad.toString(),
      );
    }
  });

  test(
    'source fallback requires URL, size, bundle and digest agreement',
    () async {
      const plan = IosUpdatePlan(_side, IosMethod.automatic);
      for (final match in [true, false]) {
        final info = (await _release(
          asset: {'label': null},
          source: {
            'apps': [
              {
                'bundleIdentifier': iosBundleId,
                'versions': [
                  {
                    'downloadURL': _url,
                    'size': 100,
                    'version': '3.3.42',
                    'buildVersion': '250',
                    'minOSVersion': '15.1',
                    'sha256': (match ? 'a' : 'b') * 64,
                  },
                ],
              },
            ],
          },
        ))!;
        expect(info.hasUpdate, isTrue);
        expect(plan.handoff(info) != null, match);
      }
    },
  );

  test(
    'handlers alone cannot infer ownership; conflicting or managed channels stay safe',
    () async {
      final info = (await _release())!;
      for (final evidence in [
        <String>{},
        {'altIdentifier'},
        {'sideStore', 'altStore'},
        {'trollStore', 'trollStoreLite'},
      ]) {
        final plan = IosUpdatePlan(
          IosDetection(
            os: '16.0',
            evidence: evidence,
            available: {'apple-magnifier', 'sidestore', 'altstore'},
          ),
          IosMethod.automatic,
        );
        expect(plan.effective, IosMethod.manual);
        expect(plan.handoff(info), isNull);
      }
      for (final distributor in [
        'appStore',
        'testFlight',
        'marketplace',
        'web',
      ]) {
        final d = IosDetection(
          os: '18.6',
          distributor: distributor,
          available: {'sidestore'},
        );
        expect(IosUpdatePlan(d, IosMethod.sideStore).handoff(info), isNull);
        final container = ProviderContainer(
          overrides: [
            iosUpdateInstallerProvider.overrideWithValue(
              _Installer(detection: d),
            ),
          ],
        );
        addTearDown(container.dispose);
        expect(await container.read(updateCheckerProvider.future), isNull);
      }
    },
  );

  test(
    'LiveContainer guest takes priority over a signed host and stale standalone preference',
    () async {
      final info = (await _release())!;
      const guest = IosDetection(
        os: '16.1',
        evidence: {'lcEnvironment', 'lcBundle', 'sideStore'},
        available: {'sidestore', 'livecontainer'},
      );
      SharedPreferences.setMockInitialValues({iosMethodKey: 'sideStore'});
      final container = ProviderContainer(
        overrides: [
          iosUpdateInstallerProvider.overrideWithValue(
            _Installer(detection: guest),
          ),
        ],
      );
      addTearDown(container.dispose);
      expect(
        (await container.read(iosPlanProvider.future)).method,
        IosMethod.automatic,
      );
      expect(
        (await SharedPreferences.getInstance()).getString(iosMethodKey),
        'sideStore',
      );
      for (final method in [IosMethod.automatic, IosMethod.liveContainer]) {
        final plan = IosUpdatePlan(guest, method);
        expect(plan.detection.detected, IosMethod.liveContainer);
        expect(plan.mismatch, isFalse);
        expect(plan.handoff(info)?.scheme, 'livecontainer');
        expect(plan.handoff(info)?.queryParameters['url'], _url);
      }
      expect(
        const IosUpdatePlan(guest, IosMethod.sideStore).handoff(info),
        isNull,
      );
    },
  );

  test(
    'retired preference keeps opening LiveContainer when only the host signer is detected',
    () async {
      SharedPreferences.setMockInitialValues({iosMethodKey: 'liveSideStore'});
      final container = ProviderContainer(
        overrides: [iosUpdateInstallerProvider.overrideWithValue(_Installer())],
      );
      addTearDown(container.dispose);
      final plan = await container.read(iosPlanProvider.future);
      expect(plan.method, IosMethod.liveContainer);
      expect(plan.handoff((await _release())!)?.scheme, 'livecontainer');
    },
  );

  test(
    'Magnifier alone cannot enable full TrollStore outside supported iOS versions',
    () async {
      final info = (await _release())!;
      for (final os in [
        '16.6.1',
        '16.7.0',
        '16.7.1',
        '17.0.0',
        '17.0.1',
        '18.6',
      ]) {
        final detection = IosDetection(os: os, available: {'apple-magnifier'});
        final plan = IosUpdatePlan(detection, IosMethod.trollStore);
        expect(
          plan.handoff(info) != null,
          os == '16.6.1' || os == '17.0.0',
          reason: os,
        );
        expect(
          IosUpdatePlan(detection, IosMethod.trollStoreLite).handoff(info),
          isNotNull,
        );
      }
    },
  );

  test(
    'direct links encode nested build URLs and separate source setup',
    () async {
      final info = (await _release())!;
      for (final entry in {
        IosMethod.sideStore: 'sidestore',
        IosMethod.altStore: 'altstore-classic',
        IosMethod.trollStore: 'apple-magnifier',
        IosMethod.trollStoreLite: 'apple-magnifier',
        IosMethod.feather: 'feather',
      }.entries) {
        final plan = IosUpdatePlan(
          IosDetection(os: '16.6', available: {entry.value}),
          entry.key,
        );
        final url = plan.handoff(info)!;
        expect(url.scheme, entry.value);
        expect(url.host, 'install');
        if (entry.key == IosMethod.feather) {
          expect(url.path, '/$_url');
        } else {
          expect(url.queryParameters['url'], _url);
        }
        expect(
          plan.handoff(info, source: true)?.host,
          entry.key.troll ? null : 'source',
        );
      }
    },
  );

  test(
    'only verified bounded plists reach the native validator and only approved packages are exported',
    () async {
      final root = await Directory.systemTemp.createTemp('mirushin-ipa-test');
      addTearDown(() => root.delete(recursive: true));
      const channel = MethodChannel('mirushin/ios_update');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var validates = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'validate');
        expect(call.arguments['app'], [1, 2]);
        expect(call.arguments['widget'], [3, 4]);
        expect(call.arguments['build'], 250);
        validates++;
        return 250;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      for (final scenario in ['digest', 'widget', 'path', 'valid']) {
        final zip = Archive()
          ..addFile(ArchiveFile.bytes('Payload/Runner.app/Info.plist', [1, 2]));
        if (scenario != 'widget') {
          zip.addFile(
            ArchiveFile.bytes(
              'Payload/Runner.app/PlugIns/MiruShinWidgets.appex/Info.plist',
              [3, 4],
            ),
          );
        }
        if (scenario == 'path') {
          zip.addFile(ArchiveFile.bytes('../unsafe', [0]));
        }
        final bytes = ZipEncoder().encode(zip);
        final info = (await _release(
          asset: {
            'size': bytes.length,
            if (scenario != 'digest')
              'digest': 'sha256:${sha256.convert(bytes)}',
          },
        ))!;
        final installer = IpaInstaller(
          independent: true,
          dio: Dio()..httpClientAdapter = _Response(bytes),
          cacheRoot: () async => root,
        );
        final transfer = installer.prepare(
          info,
          CancelToken(),
          (received, total) => expect(total, bytes.length),
        );
        if (scenario == 'valid') {
          expect(await File((await transfer).path).readAsBytes(), bytes);
        } else {
          await expectLater(transfer, throwsFormatException);
        }
        expect(
          root
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.part')),
          isEmpty,
        );
      }
      expect(validates, 1);
    },
  );

  Future<void> show(
    WidgetTester tester,
    _Installer installer,
    Widget page, {
    bool update = true,
    ThemeData? theme,
  }) async {
    final info = await _release(current: update ? '3.3.42+249' : '3.3.42+250');
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          iosUpdateInstallerProvider.overrideWithValue(installer),
          updateCheckerProvider.overrideWith((ref) async => info),
        ],
        child: MaterialApp(
          theme: EditorialTheme.fromLegacy(theme ?? AppTheme.dark()),
          localizationsDelegates: const [LibraryTestLabels()],
          home: Scaffold(body: page),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final theme in [
    AppTheme.light(accent: Colors.teal),
    AppTheme.oled(accent: Colors.amber),
  ]) {
    testWidgets(
      'update method uses the selected ${theme.brightness.name} accent',
      (tester) async {
        await show(
          tester,
          _Installer(),
          const SettingsPage(section: 'app'),
          update: false,
          theme: theme,
        );
        final label = tester.widget<Text>(find.text('Automatic (SideStore)'));
        expect(
          label.style?.color,
          EditorialTheme.fromLegacy(theme).colorScheme.primary,
        );
      },
    );
  }

  testWidgets(
    'App information shows compact automatic detection without an update; details and override are separate',
    (tester) async {
      final ios = _Installer();
      await show(
        tester,
        ios,
        const SettingsPage(section: 'app'),
        update: false,
      );
      expect(find.text('Automatic (SideStore)'), findsOneWidget);
      expect(find.text('Available URL handlers'), findsNothing);
      await tester.tap(find.byTooltip('Detection details'));
      await tester.pumpAndSettle();
      expect(find.text('• SideStore signing metadata'), findsOneWidget);
      await tester.tap(find.text('Re-detect'));
      await tester.pumpAndSettle();
      expect(ios.probes, 2);
      await tester.tap(find.text('Automatic (SideStore)'));
      await tester.pumpAndSettle();
      expect(find.text('SideStore'), findsOneWidget);
      expect(find.text('LiveContainer'), findsOneWidget);
      expect(find.textContaining('LiveContainer'), findsOneWidget);
      await tester.ensureVisible(find.text('Manual installation'));
      await tester.tap(find.text('Manual installation'));
      await tester.pumpAndSettle();
      expect(
        (await SharedPreferences.getInstance()).getString(iosMethodKey),
        'manual',
      );
      expect(find.text('Manual installation'), findsOneWidget);
      expect(ios.uri, isNull);
    },
  );

  testWidgets(
    'startup handles newer build after prior dismissal, never starts an unattended transfer',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'startup.updatePopup.dismissedVersion': 'v3.3.42+249',
      });
      final ios = _Installer();
      await show(tester, ios, const StartupUpdatePopup());
      expect(find.text('Automatic (SideStore)'), findsOneWidget);
      expect(ios.uri, isNull);
      expect(ios.shared, isFalse);
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(ios.uri, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(ios.probes, 2);
      await tester.ensureVisible(find.text('Open in SideStore'));
      await tester.tap(find.text('Open in SideStore'));
      await tester.pumpAndSettle();
      expect(ios.uri?.queryParameters['url'], _url);
      expect(
        (await SharedPreferences.getInstance()).getString(iosPendingKey),
        '3.3.42+250',
      );
      expect(find.text('Update'), findsNothing);
      expect(ios.cleared, 0);
    },
  );

  testWidgets('changed installer blocks a stale confirmation after resume', (
    tester,
  ) async {
    final ios = _Installer();
    await show(tester, ios, const SettingsPage(section: 'app'));
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    ios.detection = const IosDetection(os: '18.6', evidence: {'lcBundle'});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Open in SideStore'));
    await tester.tap(find.text('Open in SideStore'));
    await tester.pumpAndSettle();
    expect(ios.uri, isNull);
    expect(find.text('Automatic (LiveContainer)'), findsOneWidget);
    expect(find.textContaining('Update details changed.'), findsOneWidget);
  });

  testWidgets(
    'failed handoff offers verified export; cancellation never shares a partial IPA',
    (tester) async {
      final ios = _Installer()..openResult = false;
      await show(tester, ios, const SettingsPage(section: 'app'));
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Open in SideStore'));
      await tester.tap(find.text('Open in SideStore'));
      await tester.pumpAndSettle();
      expect(
        (await SharedPreferences.getInstance()).get(iosPendingKey),
        isNull,
      );
      ios.pause = true;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Verify and share IPA'));
      await tester.tap(find.text('Verify and share IPA'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(ios.shared, isFalse);
      ios.pause = false;
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Verify and share IPA'));
      await tester.tap(find.text('Verify and share IPA'));
      await tester.pumpAndSettle();
      expect(ios.shared, isTrue);
    },
  );

  testWidgets(
    'Apple profiles hide IPA options even without a distributor signal',
    (tester) async {
      await show(
        tester,
        _Installer(
          independent: false,
          detection: const IosDetection(os: '16.0'),
        ),
        const SettingsPage(section: 'app'),
      );
      expect(find.text('Update method'), findsNothing);
      expect(find.text('Update'), findsNothing);
      expect(find.textContaining('Managed by'), findsOneWidget);
    },
  );

  testWidgets(
    'cold launch confirms the running version at or above the pending build',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        iosPendingKey: '3.3.42+250',
        iosMethodKey: 'old',
      });
      final ios = _Installer();
      final container = ProviderContainer(
        overrides: [iosUpdateInstallerProvider.overrideWithValue(ios)],
      );
      addTearDown(container.dispose);
      expect(
        (await container.read(iosPlanProvider.future)).method,
        IosMethod.automatic,
      );
      expect(ios.cleared, 0);
      AppConstants.appVersion = '3.3.42+251';
      container.invalidate(iosPlanProvider);
      await tester.pump(Duration.zero);
      expect(
        (await container.read(iosPlanProvider.future)).confirmed,
        '3.3.42+251',
      );
      expect(ios.cleared, 1);
      expect(
        (await SharedPreferences.getInstance()).get(iosPendingKey),
        isNull,
      );
    },
  );
}
