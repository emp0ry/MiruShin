@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/features/settings/application/android_updates.dart';
import 'package:mirushin/features/settings/application/update_checker_provider.dart';
import 'package:mirushin/features/settings/application/update_install_controller.dart';
import 'package:mirushin/features/settings/data/android_update_installer.dart';
import 'package:mirushin/features/settings/data/android_update_installer_io.dart';
import 'package:mirushin/features/settings/domain/update_models.dart';
import 'package:mirushin/features/settings/presentation/settings_page.dart';
import 'package:mirushin/features/settings/presentation/startup_update_popup.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

const _tag = 'v3.3.37';
const _arm = 'arm64-v8a';
const _bytes = [1, 2, 3, 4];

UpdateAsset _apk([String abi = _arm, String? url, String? digest]) {
  final suffix = abi.isEmpty ? '' : '-$abi';
  final name = 'MiruShin-android-$_tag$suffix.apk';
  return UpdateAsset(
    name: name,
    size: _bytes.length,
    downloadUrl:
        url ??
        'https://github.com/emp0ry/MiruShin/releases/download/$_tag/$name',
    digest: digest ?? 'sha256:${sha256.convert(_bytes)}',
  );
}

UpdateInfo _release(List<UpdateAsset> assets, {bool newer = true}) =>
    UpdateInfo(
      tagName: _tag,
      releaseUrl: 'https://github.com/emp0ry/MiruShin/releases/latest',
      hasUpdate: newer,
      assets: assets,
    );

class _Android implements AndroidUpdateInstaller {
  @override
  String get abi => _arm;
  int prepared = 0;
  int installed = 0;
  String? error;
  bool pause = false;
  CancelToken? active;

  @override
  Future<void> clearCache() async {}

  @override
  Future<void> prepare(
    UpdateAsset asset,
    CancelToken cancel,
    ProgressCallback progress,
  ) async {
    prepared++;
    active = cancel;
    progress(1, 4);
    if (pause) await cancel.whenCancel;
  }

  @override
  Future<void> install(UpdateAsset asset, String version) async {
    expect(version, '3.3.37');
    expect(asset.name, _apk().name);
    installed++;
    if (error != null) throw PlatformException(code: error!);
  }
}

class _Response implements HttpClientAdapter {
  _Response(this.bytes);
  final List<int> bytes;
  int calls = 0;
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    return ResponseBody.fromBytes(bytes, 200);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  test('a rebuild keeps the Android versionName and ABI split', () async {
    final android = _Android();
    final container = ProviderContainer(
      overrides: [androidUpdateInstallerProvider.overrideWithValue(android)],
    );
    addTearDown(container.dispose);
    final rebuild = UpdateInfo(
      tagName: '$_tag+250',
      buildNumber: 250,
      hasUpdate: true,
      releaseUrl: '',
      assets: [
        _apk(_arm, _apk().downloadUrl.replaceFirst(_tag, '$_tag%2B250')),
      ],
    );
    await container
        .read(updateInstallControllerProvider.notifier)
        .install(rebuild);
    expect(android.installed, 1);
    expect(
      container.read(updateInstallControllerProvider).phase,
      UpdatePhase.ready,
    );
  });

  test('selects the running Android ABI regardless of release order', () {
    final assets = [_apk('x86_64'), _apk(''), _apk('armeabi-v7a'), _apk()];
    for (final (cpu, suffix) in [
      (Abi.androidArm64, _arm),
      (Abi.androidArm, 'armeabi-v7a'),
      (Abi.androidX64, 'x86_64'),
    ]) {
      final abi = androidApkAbi(cpu);
      expect(abi, suffix);
      expect(
        selectAndroidUpdateAsset(_release(assets), abi!)?.name,
        _apk(suffix).name,
      );
    }
    expect(androidApkAbi(Abi.androidIA32), isNull);
    expect(androidApkAbi(Abi.linuxX64), isNull);
    expect(
      selectAndroidUpdateAsset(_release([_apk('')]), _arm)?.name,
      _apk('').name,
    );
    expect(selectAndroidUpdateAsset(_release([_apk('')]), 'x86'), isNull);
  });

  test(
    'no cross-ABI fallback, duplicates, forged URLs, stale or unverified updates',
    () {
      for (final update in [
        _release([_apk('x86_64'), _apk('')]),
        _release([_apk(), _apk()]),
        _release([_apk(_arm, 'https://example.org/other.apk')]),
        _release([_apk(_arm, null, 'sha256:bad')]),
        _release([_apk()], newer: false),
      ]) {
        expect(selectAndroidUpdateAsset(update, _arm), isNull);
      }
    },
  );

  test(
    'verified cache is reused, bad size or digest never reaches the installer',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'mirushin-android-test-',
      );
      addTearDown(() => root.delete(recursive: true));
      final apk = _apk();
      final file = File(
        '${root.path}/mirushin-updates/${apk.sha256Digest}.apk',
      );
      final client = Dio();
      final installer = ApkInstaller(
        abi: _arm,
        dio: client,
        cacheRoot: () async => root,
      );
      Future<void> prepare() =>
          installer.prepare(apk, CancelToken(), (_, _) {});
      for (final bytes in [
        [1, 2],
        [1, 2, 3, 4, 5],
        [4, 3, 2, 1],
      ]) {
        client.httpClientAdapter = _Response(bytes);
        await expectLater(
          prepare(),
          throwsA(anyOf(isA<FormatException>(), isA<DioException>())),
        );
        expect(await file.parent.list().toList(), isEmpty);
      }
      final adapter = _Response(_bytes);
      client.httpClientAdapter = adapter;
      await prepare();
      await prepare();
      expect(adapter.calls, 1);
      expect(await file.readAsBytes(), _bytes);

      const channel = MethodChannel('mirushin/android_update');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'install');
        expect(call.arguments, {
          'sha256': apk.sha256Digest,
          'version': '3.3.37',
        });
        throw PlatformException(code: 'invalid_apk');
      });
      await expectLater(
        installer.install(apk, '3.3.37'),
        throwsA(isA<PlatformException>()),
      );
      expect(await file.exists(), isFalse);
    },
  );

  test('controller can verify a fresh APK while reporting progress', () async {
    final root = await Directory.systemTemp.createTemp('mirushin-update-');
    addTearDown(() => root.delete(recursive: true));
    final adapter = _Response(_bytes);
    final installer = ApkInstaller(
      abi: _arm,
      dio: Dio()..httpClientAdapter = adapter,
      cacheRoot: () async => root,
    );
    final container = ProviderContainer(
      overrides: [
        androidUpdateInstallerProvider.overrideWithValue(installer),
        updateNetworkProvider.overrideWith(
          (ref) => Stream.value([ConnectivityResult.mobile]),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(canAutoDownloadProvider, (_, _) {});
    await container.read(updateNetworkProvider.future);
    final controller = container.read(updateInstallControllerProvider.notifier);
    final release = _release([_apk()]);
    await controller.autoDownload(release);
    final state = container.read(updateInstallControllerProvider);
    expect(state.phase, UpdatePhase.ready, reason: state.error);

    const channel = MethodChannel('mirushin/android_update');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var installs = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'install');
      installs++;
      return null;
    });
    await controller.install(release);
    expect(installs, 1);
    expect(adapter.calls, 1);
  });

  test(
    'any network starts the download without opening the installer',
    () async {
      final network = StreamController<List<ConnectivityResult>>();
      final android = _Android()..pause = true;
      final container = ProviderContainer(
        overrides: [
          androidUpdateInstallerProvider.overrideWithValue(android),
          updateNetworkProvider.overrideWith((ref) => network.stream),
        ],
      );
      addTearDown(network.close);
      addTearDown(container.dispose);
      container.listen(canAutoDownloadProvider, (_, _) {});
      final controller = container.read(
        updateInstallControllerProvider.notifier,
      );
      final release = _release([_apk()]);
      network.add([ConnectivityResult.none]);
      await container.pump();
      await controller.autoDownload(release);
      expect(android.prepared, 0);
      network.add([ConnectivityResult.mobile]);
      await container.pump();
      final downloading = controller.autoDownload(release);
      expect(container.read(updateInstallControllerProvider).progress, .25);
      expect(await controller.install(release), isTrue);
      expect(android.prepared, 1);
      for (final type in ConnectivityResult.values.where(
        (type) => type != ConnectivityResult.none,
      )) {
        network.add([type]);
        await container.pump();
        expect(container.read(canAutoDownloadProvider), isTrue);
        expect(android.active!.isCancelled, isFalse);
      }
      network.add([ConnectivityResult.none]);
      await container.pump();
      await downloading;
      expect(android.active!.isCancelled, isTrue);
      expect(android.installed, 0);
      expect(
        container.read(updateInstallControllerProvider).phase,
        UpdatePhase.idle,
      );
    },
  );

  Future<void> show(
    WidgetTester tester,
    _Android? android,
    Widget page, {
    Stream<List<ConnectivityResult>>? network,
    bool update = true,
    Future<UpdateInfo?> Function()? check,
  }) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          androidUpdateInstallerProvider.overrideWithValue(android),
          updateNetworkProvider.overrideWith(
            (ref) => network ?? Stream.value([ConnectivityResult.mobile]),
          ),
          updateCheckerProvider.overrideWith((ref) async {
            if (check != null) return check();
            return _release([_apk('x86_64'), _apk()], newer: update);
          }),
        ],
        child: MaterialApp(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          localizationsDelegates: const [LibraryTestLabels()],
          home: Scaffold(body: page),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'startup downloads on mobile data and waits for Install before requesting permission',
    (tester) async {
      final android = _Android()..error = 'permission_denied';
      await show(tester, android, const StartupUpdatePopup());
      expect(android.prepared, 1);
      expect(android.installed, 0);
      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Allow MiruShin'), findsOneWidget);
      android.error = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(android.installed, 2);
      expect(find.text('Install'), findsOneWidget);
    },
  );

  testWidgets('startup retries when connectivity returns but respects Cancel', (
    tester,
  ) async {
    final network = StreamController<List<ConnectivityResult>>.broadcast();
    addTearDown(network.close);
    final android = _Android()..pause = true;
    await show(
      tester,
      android,
      const StartupUpdatePopup(),
      network: network.stream,
    );
    Future<void> connect(ConnectivityResult type) async {
      network.add([type]);
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    await connect(ConnectivityResult.wifi);
    expect(android.prepared, 1);
    await connect(ConnectivityResult.mobile);
    expect(android.active!.isCancelled, isFalse);
    expect(android.prepared, 1);
    await connect(ConnectivityResult.none);
    expect(android.active!.isCancelled, isTrue);
    await connect(ConnectivityResult.ethernet);
    expect(android.prepared, 2);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(android.active!.isCancelled, isTrue);
    await connect(ConnectivityResult.mobile);
    await connect(ConnectivityResult.wifi);
    expect(android.prepared, 2);
    expect(android.installed, 0);
    expect(find.text('Update'), findsOneWidget);
  });

  testWidgets('skipping a release suppresses automatic transfer', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'startup.updatePopup.dismissedVersion': _tag,
    });
    final android = _Android();
    await show(tester, android, const StartupUpdatePopup());
    expect(android.prepared, 0);
    expect(find.text('Update'), findsNothing);
  });

  testWidgets('App information can install without the startup popup', (
    tester,
  ) async {
    final android = _Android();
    await show(tester, android, const SettingsPage(section: 'app'));
    expect(android.prepared, 0);
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(android.installed, 1);
    expect(find.textContaining('Ready to install'), findsOneWidget);
  });

  testWidgets(
    'App information checks again without an Android installer and handles retries',
    (tester) async {
      final pending = Completer<UpdateInfo?>();
      var checks = 0;
      await show(
        tester,
        null,
        const SettingsPage(section: 'app'),
        check: () async {
          switch (++checks) {
            case 1:
              return _release([], newer: false);
            case 2:
              return pending.future;
            case 3:
              return null;
            default:
              return _release([]);
          }
        },
      );
      final check = find.text('Check for updates');
      expect(check, findsOneWidget);
      expect(checks, 1);
      await tester.tap(check);
      await tester.pump();
      await tester.pump();
      final checking = find.text('Checking for updates…');
      expect(checking, findsOneWidget);
      await tester.tap(checking);
      await tester.pump();
      expect(checks, 2);
      pending.complete(_release([], newer: false));
      await tester.pumpAndSettle();
      final current = find.textContaining('MiruShin is up to date.');
      expect(current, findsOneWidget);
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(current, findsNothing);
      final failed = find.textContaining('Could not check for updates.');
      expect(failed, findsOneWidget);
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(failed, findsNothing);
      expect(find.text('New version available'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
      expect(check, findsNothing);
      expect(checks, 4);
    },
  );

  testWidgets(
    'App information keeps manual checks without an auto-download switch',
    (tester) async {
      await show(
        tester,
        _Android(),
        const SettingsPage(section: 'app'),
        update: false,
      );
      expect(find.text('Check for updates'), findsOneWidget);
      expect(find.byType(CompactSwitch), findsNothing);
    },
  );
}
