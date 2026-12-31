import 'dart:async';
import 'dart:ui' show AppExitType, Rect;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/constants/app_constants.dart';
import '../data/android_update_installer.dart';
import '../data/desktop_update_installer.dart';
import '../domain/ios_update_models.dart';
import '../domain/update_models.dart';
import 'android_updates.dart';
import 'ios_updates.dart';
import 'update_checker_provider.dart' show updateCheckerProvider;

enum UpdatePhase { idle, downloading, preparing, ready, restarting, failed }

class UpdateInstallState {
  const UpdateInstallState({
    this.phase = UpdatePhase.idle,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
    this.canCancel = false,
    this.cancelledVersion,
  });

  final UpdatePhase phase;
  final int receivedBytes;
  final int totalBytes;
  final String? error;
  final bool canCancel;
  final String? cancelledVersion;

  bool canAutoDownload(String version) =>
      phase == UpdatePhase.idle && cancelledVersion != version;

  bool get isBusy =>
      phase == UpdatePhase.downloading ||
      phase == UpdatePhase.preparing ||
      phase == UpdatePhase.restarting;

  double? get progress {
    if (phase != UpdatePhase.downloading || totalBytes <= 0) return null;
    return (receivedBytes / totalBytes).clamp(0, 1);
  }
}

final desktopUpdateInstallerProvider = Provider<DesktopUpdateInstaller>((ref) {
  return createDesktopUpdateInstaller();
});

final updateInstallControllerProvider =
    NotifierProvider<UpdateInstallController, UpdateInstallState>(
      UpdateInstallController.new,
    );

class UpdateInstallController extends Notifier<UpdateInstallState> {
  /// As long as the updater waits for the app to close.
  static const Duration _exitDeadline = Duration(minutes: 3);

  CancelToken? _download;

  @override
  UpdateInstallState build() {
    ref.onDispose(() => _download?.cancel());
    return const UpdateInstallState();
  }

  void cancelDownload() => _download?.cancel();

  Future<void> autoDownload(UpdateInfo update) async {
    final installer = ref.read(androidUpdateInstallerProvider);
    if (installer == null) return;
    final asset = selectAndroidUpdateAsset(update, installer.abi);
    if (asset == null ||
        !state.canAutoDownload(update.versionLabel) ||
        !ref.read(canAutoDownloadProvider)) {
      return;
    }
    await _prepareAndroid(installer, update, asset, automatic: true);
  }

  Future<void> _prepareAndroid(
    AndroidUpdateInstaller installer,
    UpdateInfo update,
    UpdateAsset asset, {
    required bool automatic,
  }) async {
    final cancel = _download = CancelToken();
    // Stop an unattended transfer only when all connections are lost.
    var interrupted = false;
    final subscription = automatic
        ? ref.listen(canAutoDownloadProvider, (_, allowed) {
            if (!allowed && !cancel.isCancelled) {
              interrupted = true;
              cancel.cancel();
            }
          })
        : null;
    state = const UpdateInstallState(
      phase: UpdatePhase.downloading,
      canCancel: true,
    );
    try {
      await installer.prepare(asset, cancel, (received, total) {
        if (!ref.mounted || cancel.isCancelled) return;
        state = UpdateInstallState(
          phase: received == total
              ? UpdatePhase.preparing
              : UpdatePhase.downloading,
          receivedBytes: received,
          totalBytes: total,
          canCancel: true,
        );
      });
      if (!ref.mounted || cancel.isCancelled) return;
      if (!automatic) {
        state = const UpdateInstallState(phase: UpdatePhase.preparing);
        await installer.install(asset, update.marketingTag.substring(1));
      }
      // A successful handoff is not proof of installation. Android can still
      // cancel it. Keep the APK available for retry without closing Flutter.
      if (ref.mounted) {
        state = const UpdateInstallState(phase: UpdatePhase.ready);
      }
    } catch (error) {
      if (!ref.mounted || cancel.isCancelled) return;
      state = switch (error) {
        PlatformException(code: 'background') => const UpdateInstallState(
          phase: UpdatePhase.ready,
        ),
        _ => UpdateInstallState(
          phase: UpdatePhase.failed,
          error: switch (error) {
            PlatformException(code: 'permission_denied') =>
              'Allow MiruShin to install apps in Android settings and try again.',
            PlatformException(code: 'invalid_apk') =>
              'The APK does not match this installation or is not newer.',
            PlatformException() ||
            MissingPluginException() => 'Could not open the Android installer.',
            FormatException() => 'The downloaded update failed verification.',
            DioException() => 'Could not download the update.',
            _ => 'Could not prepare the update.',
          },
        ),
      };
    } finally {
      subscription?.close();
      _download = null;
      if (ref.mounted && cancel.isCancelled) {
        // Retry after reconnection. Respect a user's Cancel
        // for this release until the next launch.
        state = UpdateInstallState(
          cancelledVersion: interrupted ? null : update.versionLabel,
        );
      }
    }
  }

  bool canInstall(UpdateInfo update) {
    final ios = ref.read(iosUpdateInstallerProvider);
    if (ios != null) {
      return ios.independent && selectIosUpdateAsset(update) != null;
    }
    final android = ref.read(androidUpdateInstallerProvider);
    if (android != null) {
      return selectAndroidUpdateAsset(update, android.abi) != null;
    }
    final DesktopUpdateInstaller installer = ref.read(
      desktopUpdateInstallerProvider,
    );
    final DesktopUpdatePlatform? platform = installer.platform;
    if (!installer.isSupported || platform == null) return false;
    final UpdateAsset? asset = selectDesktopUpdateAsset(
      update.assets,
      platform,
    );
    return asset?.sha256Digest != null;
  }

  /// Returns false when this installation cannot be updated in place and the
  /// caller should offer the release page instead.
  Future<bool> install(UpdateInfo update) async {
    if (state.isBusy) return true;
    // iOS requires an explicit choice of handoff or verified file export.
    if (ref.read(iosUpdateInstallerProvider) != null) return true;
    final android = ref.read(androidUpdateInstallerProvider);
    if (android != null) {
      final asset = selectAndroidUpdateAsset(update, android.abi);
      if (asset == null) return false;
      await _prepareAndroid(android, update, asset, automatic: false);
      return true;
    }

    final DesktopUpdateInstaller installer = ref.read(
      desktopUpdateInstallerProvider,
    );
    final DesktopUpdatePlatform? platform = installer.platform;
    if (!installer.isSupported || platform == null) return false;

    final UpdateAsset? asset = selectDesktopUpdateAsset(
      update.assets,
      platform,
    );
    if (asset?.sha256Digest == null) return false;

    state = const UpdateInstallState(phase: UpdatePhase.downloading);
    try {
      await installer.prepareAndLaunch(
        update: update,
        asset: asset!,
        onProgress:
            (
              DesktopUpdatePreparationPhase phase,
              int receivedBytes,
              int totalBytes,
            ) {
              state = UpdateInstallState(
                phase: phase == DesktopUpdatePreparationPhase.downloading
                    ? UpdatePhase.downloading
                    : UpdatePhase.preparing,
                receivedBytes: receivedBytes,
                totalBytes: totalBytes,
              );
            },
      );
      state = const UpdateInstallState(phase: UpdatePhase.restarting);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await ServicesBinding.instance.exitApplication(AppExitType.cancelable);
      // Windows always answers "cancel" at once and closes the app after its
      // cleanup, which can take a few seconds.
      await Future<void>.delayed(_exitDeadline);
      if (!ref.mounted) return true;
      state = const UpdateInstallState(
        phase: UpdatePhase.failed,
        error: 'The app could not close to finish the update.',
      );
    } catch (error) {
      state = UpdateInstallState(
        phase: UpdatePhase.failed,
        error: error.toString(),
      );
    }
    return true;
  }

  Future<bool> installIos(
    UpdateInfo update,
    IosUpdatePlan confirmed, {
    required Rect origin,
    bool export = false,
    bool source = false,
  }) async {
    final installer = ref.read(iosUpdateInstallerProvider);
    final asset = selectIosUpdateAsset(update);
    if (installer == null ||
        !installer.independent ||
        state.isBusy ||
        asset == null ||
        !isNewerVersion(update.versionLabel, AppConstants.appVersion) ||
        confirmed.detection.managed) {
      return false;
    }
    bool stillCurrent() =>
        confirmed.matches(ref.read(iosPlanProvider).asData?.value) &&
        ref.read(updateCheckerProvider).asData?.value == update;
    const changed = UpdateInstallState(
      phase: UpdatePhase.failed,
      error: 'Update details changed. Review them and try again.',
    );
    if (!stillCurrent()) {
      state = changed;
      return false;
    }
    final uri = confirmed.handoff(update, source: source);
    if (!export && uri == null) return false;
    final cancel = _download = CancelToken();
    state = const UpdateInstallState(phase: UpdatePhase.preparing);
    var handedOff = false;
    String? pending;
    SharedPreferences? prefs;
    try {
      String? file;
      var build = update.buildNumber;
      if (export) {
        state = UpdateInstallState(
          phase: UpdatePhase.downloading,
          totalBytes: asset.size,
          canCancel: true,
        );
        final package = await installer.prepare(update, cancel, (
          received,
          total,
        ) {
          if (!ref.mounted || cancel.isCancelled) return;
          state = UpdateInstallState(
            phase: received >= total
                ? UpdatePhase.preparing
                : UpdatePhase.downloading,
            receivedBytes: received,
            totalBytes: total,
            canCancel: true,
          );
        });
        file = package.path;
        build = package.build;
      }
      if (!ref.mounted || cancel.isCancelled) return false;
      state = const UpdateInstallState(phase: UpdatePhase.preparing);
      if (!source) {
        prefs = await SharedPreferences.getInstance();
        final version = update.marketingTag.substring(1);
        pending = build == null ? version : '$version+$build';
        // The OS can terminate us as soon as the installer takes over.
        await prefs.setString(iosPendingKey, pending);
      }
      if (!ref.mounted || cancel.isCancelled) return false;
      if (!stillCurrent()) {
        state = changed;
        return false;
      }
      handedOff = file == null
          ? await installer.open(uri!)
          : await installer.share(file, origin);
      if (!handedOff && file == null) {
        throw PlatformException(code: 'unavailable');
      }
      if (ref.mounted) state = const UpdateInstallState();
      return handedOff;
    } catch (error) {
      if (!ref.mounted ||
          cancel.isCancelled && cancel.cancelError?.error != 'oversize') {
        return false;
      }
      state = UpdateInstallState(
        phase: UpdatePhase.failed,
        error: switch (error) {
          PlatformException(code: 'incompatible_ios') =>
            'This package is incompatible with your device.',
          PlatformException(code: 'invalid_ipa') ||
          FormatException() => 'The downloaded update failed verification.',
          DioException() when !cancel.isCancelled =>
            'Could not download the update.',
          _ when cancel.isCancelled =>
            'The downloaded update failed verification.',
          _ => 'Could not open the installer. Try saving the IPA to Files.',
        },
      );
      return false;
    } finally {
      if (!handedOff &&
          pending != null &&
          prefs?.get(iosPendingKey) == pending) {
        await prefs?.remove(iosPendingKey);
      }
      _download = null;
      if (ref.mounted) {
        if (cancel.isCancelled && state.isBusy) {
          state = const UpdateInstallState();
        }
        if (pending != null) ref.invalidate(iosPlanProvider);
      }
    }
  }

  void reset() {
    if (!state.isBusy) state = const UpdateInstallState();
  }
}
