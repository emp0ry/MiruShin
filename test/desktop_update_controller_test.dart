import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/settings/application/desktop_update_controller.dart';
import 'package:mirushin/features/settings/data/desktop_update_installer_base.dart';
import 'package:mirushin/features/settings/domain/update_models.dart';

class _Installer implements DesktopUpdateInstaller {
  int launches = 0;

  @override
  bool get isSupported => true;

  @override
  DesktopUpdatePlatform get platform => DesktopUpdatePlatform.windows;

  @override
  Future<void> prepareAndLaunch({
    required UpdateInfo update,
    required UpdateAsset asset,
    required DesktopUpdateProgressCallback onProgress,
  }) async => launches++;
}

void main() {
  final update = UpdateInfo(
    tagName: 'v2.6.0',
    releaseUrl: 'https://example.invalid',
    hasUpdate: true,
    assets: [
      UpdateAsset(
        name: 'MiruShin-windows-v2.6.0-setup.exe',
        downloadUrl: 'https://example.invalid/windows.exe',
        size: 3,
        digest: 'sha256:${'a' * 64}',
      ),
    ],
  );

  testWidgets('an app that is still closing has not failed to update', (
    t,
  ) async {
    final installer = _Installer();
    final container = ProviderContainer(
      overrides: [desktopUpdateInstallerProvider.overrideWithValue(installer)],
    );
    addTearDown(container.dispose);
    final controller = container.read(desktopUpdateControllerProvider.notifier);
    DesktopUpdateState state() =>
        container.read(desktopUpdateControllerProvider);

    // The test binding answers "cancel" at once, as Flutter does on Windows.
    final done = controller.installAndRestart(update);
    await t.pump(const Duration(seconds: 1));
    expect(state().phase, DesktopUpdatePhase.restarting);

    // Nothing can start a second updater meanwhile.
    await t.pump(const Duration(seconds: 30));
    expect(state().phase, DesktopUpdatePhase.restarting);
    expect(await controller.installAndRestart(update), isTrue);
    expect(installer.launches, 1);

    // The updater has given up by now.
    await t.pump(const Duration(minutes: 3));
    expect(await done, isTrue);
    expect(state().phase, DesktopUpdatePhase.failed);
    expect(state().error, 'The app could not close to finish the update.');
  });
}
