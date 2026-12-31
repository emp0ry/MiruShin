import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_animations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/platform/url_opener.dart';
import '../../../core/widgets/app_logo.dart';
import '../../../core/widgets/app_text.dart';
import '../application/android_updates.dart';
import '../application/ios_updates.dart';
import '../application/update_checker_provider.dart';
import '../application/update_install_controller.dart';
import '../domain/update_models.dart' show selectAndroidUpdateAsset;
import 'ios_update_method_sheet.dart';
import 'update_labels.dart';

class StartupUpdatePopup extends ConsumerStatefulWidget {
  const StartupUpdatePopup({super.key});

  @override
  ConsumerState<StartupUpdatePopup> createState() => _StartupUpdatePopupState();
}

class _StartupUpdatePopupState extends ConsumerState<StartupUpdatePopup> {
  static const String _dismissedVersionKey =
      'startup.updatePopup.dismissedVersion';

  String? _dismissedVersion;
  String? _loadedForVersion;
  String? _loadingForVersion;
  String? _hiddenForSession;

  void _ensureDismissedVersionLoaded(String version) {
    if (_loadedForVersion == version || _loadingForVersion == version) {
      return;
    }
    _loadingForVersion = version;
    unawaited(
      SharedPreferences.getInstance().then((SharedPreferences prefs) {
        if (!mounted) return;
        setState(() {
          _dismissedVersion = prefs.getString(_dismissedVersionKey);
          _loadedForVersion = version;
          _loadingForVersion = null;
        });
      }),
    );
  }

  void _hideForSession(String version) {
    setState(() {
      _hiddenForSession = version;
    });
  }

  Future<void> _dismissVersion(String version) async {
    setState(() {
      _dismissedVersion = version;
      _hiddenForSession = version;
    });
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_dismissedVersionKey, version);
  }

  Future<void> _download(UpdateInfo info) async {
    if (ref.read(iosUpdateInstallerProvider) != null) {
      if (await showIosUpdate(ref, info) && mounted) {
        _hideForSession(info.versionLabel);
      }
      return;
    }
    final bool handled = await ref
        .read(updateInstallControllerProvider.notifier)
        .install(info);
    if (handled || !mounted) return;

    if (await openExternalUrl(info.releaseUrl)) {
      if (!mounted) return;
      // Only dismiss once the browser actually opened.
      _hideForSession(info.versionLabel);
      return;
    }

    // Couldn't open a browser: copy the link so the update stays reachable and
    // keep the popup visible instead of leaving the user with a dead button.
    await Clipboard.setData(ClipboardData(text: info.releaseUrl));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          context.t('Could not open the browser. Link copied to clipboard.'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!supportsNativeUpdates) return const SizedBox.shrink();
    final AsyncValue<UpdateInfo?> update = ref.watch(updateCheckerProvider);
    final UpdateInstallState installState = ref.watch(
      updateInstallControllerProvider,
    );
    final UpdateInfo? info = update.asData?.value;
    final ios = ref.watch(iosUpdateInstallerProvider);
    final plan = ios == null ? null : ref.watch(iosPlanProvider).asData?.value;
    final bool automaticUpdate =
        info != null &&
        ref.read(updateInstallControllerProvider.notifier).canInstall(info);
    final bool show =
        info != null &&
        info.hasUpdate &&
        (ios == null ||
            (ios.independent && plan != null && !plan.detection.managed)) &&
        _loadedForVersion == info.versionLabel &&
        _hiddenForSession != info.versionLabel &&
        _dismissedVersion != info.versionLabel;

    if (info != null && info.hasUpdate) {
      _ensureDismissedVersionLoaded(info.versionLabel);
    }

    final android = ref.watch(androidUpdateInstallerProvider);
    if (show &&
        android != null &&
        automaticUpdate &&
        installState.canAutoDownload(info.versionLabel) &&
        ref.watch(canAutoDownloadProvider)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _hiddenForSession != info.versionLabel &&
            ref.read(updateCheckerProvider).asData?.value == info) {
          unawaited(
            ref
                .read(updateInstallControllerProvider.notifier)
                .autoDownload(info),
          );
        }
      });
    }

    // Width comes from MediaQuery rather than a LayoutBuilder: this popup sits
    // in the shell Stack alongside the page, and a second LayoutBuilder here
    // collides with the shell's LayoutBuilder when the page's OverlayPortals
    // reactivate during a route transition (the debug "_RenderLayoutBuilder was
    // mutated" assert). The popup spans the full window width, so MediaQuery is
    // equivalent.
    final bool compact = MediaQuery.sizeOf(context).width < 460;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: compact ? AppSpacing.md : AppSpacing.xl,
          top: compact ? AppSpacing.sm : AppSpacing.lg,
          right: compact ? AppSpacing.md : AppSpacing.xl,
        ),
        child: Align(
          alignment: Alignment.topCenter,
          child: AnimatedSwitcher(
            duration: AppAnimations.medium,
            switchInCurve: AppAnimations.standard,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (Widget child, Animation<double> animation) {
              final Animation<double> slide = CurvedAnimation(
                parent: animation,
                curve: AppAnimations.standard,
              );
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, -0.08),
                    end: Offset.zero,
                  ).animate(slide),
                  child: child,
                ),
              );
            },
            child: show
                ? _UpdateNotificationCard(
                    key: ValueKey<String>('update-${info.versionLabel}'),
                    info: info,
                    installState: installState,
                    automaticUpdate: automaticUpdate,
                    iosMethod: plan == null
                        ? null
                        : iosMethodLabel(context, plan),
                    apkSize: android != null
                        ? selectAndroidUpdateAsset(info, android.abi)?.size
                        : null,
                    onCancel: installState.canCancel
                        ? ref
                              .read(updateInstallControllerProvider.notifier)
                              .cancelDownload
                        : null,
                    onDownload: installState.isBusy
                        ? null
                        : () => unawaited(_download(info)),
                    onDismissVersion: () =>
                        unawaited(_dismissVersion(info.versionLabel)),
                    onLater: () => _hideForSession(info.versionLabel),
                  )
                : const SizedBox.shrink(key: ValueKey<String>('no-update')),
          ),
        ),
      ),
    );
  }
}

class _UpdateNotificationCard extends StatelessWidget {
  const _UpdateNotificationCard({
    required this.info,
    required this.installState,
    required this.automaticUpdate,
    required this.iosMethod,
    required this.onDownload,
    required this.apkSize,
    required this.onCancel,
    required this.onDismissVersion,
    required this.onLater,
    super.key,
  });

  final UpdateInfo info;
  final UpdateInstallState installState;
  final bool automaticUpdate;
  final String? iosMethod;
  final VoidCallback? onDownload;
  final int? apkSize;
  final VoidCallback? onCancel;
  final VoidCallback onDismissVersion;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);

    return Semantics(
      container: true,
      liveRegion: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SizedBox(
          width: double.infinity,
          child: ClipRRect(
            borderRadius: AppRadius.all(AppRadius.xl),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      palette.glassStrongColor.withValues(alpha: 0.94),
                      palette.glassColor.withValues(alpha: 0.9),
                    ],
                  ),
                  borderRadius: AppRadius.all(AppRadius.xl),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.75),
                    width: 1.2,
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.2),
                      blurRadius: 34,
                      offset: const Offset(0, 18),
                    ),
                  ],
                ),
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    final bool compact = constraints.maxWidth < 420;
                    return Padding(
                      padding: EdgeInsets.all(
                        compact ? AppSpacing.md : AppSpacing.lg,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: <Widget>[
                              SizedBox(
                                width: compact ? 40 : 44,
                                height: compact ? 40 : 44,
                                child: FittedBox(
                                  fit: BoxFit.contain,
                                  child: const AppLogo(compact: true),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.md),
                              Expanded(
                                child: Text.rich(
                                  TextSpan(
                                    children: <InlineSpan>[
                                      TextSpan(text: context.t('New Update')),
                                      TextSpan(
                                        text: '  ${info.versionLabel}',
                                        style: TextStyle(
                                          color: scheme.primary,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ),
                                  maxLines: compact ? 2 : 1,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      (compact
                                              ? textTheme.titleSmall
                                              : textTheme.titleMedium)
                                          ?.copyWith(
                                            color: palette.textPrimaryColor,
                                            fontWeight: FontWeight.w800,
                                          ),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Transform.translate(
                                offset: const Offset(0, 2),
                                child: FilledButton.icon(
                                  onPressed: onDownload,
                                  icon: installState.isBusy
                                      ? const SizedBox.square(
                                          dimension: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.download_rounded),
                                  label: Text(
                                    compact &&
                                            installState.phase ==
                                                UpdatePhase.preparing
                                        ? '…'
                                        : updateButtonLabel(
                                            context,
                                            installState,
                                            automaticUpdate: automaticUpdate,
                                          ),
                                  ),
                                  style: FilledButton.styleFrom(
                                    visualDensity: compact
                                        ? VisualDensity.compact
                                        : VisualDensity.standard,
                                    padding: EdgeInsets.symmetric(
                                      horizontal: compact
                                          ? AppSpacing.md
                                          : AppSpacing.lg,
                                      vertical: compact ? 9 : 11,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (iosMethod != null &&
                              installState.phase == UpdatePhase.idle)
                            Text(iosMethod!, style: textTheme.bodySmall),
                          if (apkSize != null &&
                              installState.phase == UpdatePhase.idle) ...[
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              apkDownloadHint(context, apkSize!),
                              style: textTheme.bodySmall,
                            ),
                          ],
                          if (installState.phase !=
                              UpdatePhase.idle) ...<Widget>[
                            const SizedBox(height: AppSpacing.md),
                            _UpdateProgress(state: installState),
                          ],
                          const SizedBox(height: AppSpacing.lg),
                          _UpdateActions(
                            enabled: !installState.isBusy,
                            onCancel: onCancel,
                            onDismissVersion: onDismissVersion,
                            onLater: onLater,
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _UpdateActions extends StatelessWidget {
  const _UpdateActions({
    required this.enabled,
    required this.onCancel,
    required this.onDismissVersion,
    required this.onLater,
  });

  final bool enabled;
  final VoidCallback? onCancel;
  final VoidCallback onDismissVersion;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: _QuietUpdateButton(
            onPressed: enabled ? onDismissVersion : null,
            label: context.t("Don't Show Again"),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: _QuietUpdateButton(
            onPressed: onCancel ?? (enabled ? onLater : null),
            label: context.t(onCancel == null ? 'Later' : 'Cancel'),
          ),
        ),
      ],
    );
  }
}

class _QuietUpdateButton extends StatelessWidget {
  const _QuietUpdateButton({required this.onPressed, required this.label});

  final VoidCallback? onPressed;
  final String label;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: palette.textSecondaryColor,
        backgroundColor: palette.surfaceSoftColor.withValues(alpha: 0.5),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.lg),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
      ),
      child: AppText(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
      ),
    );
  }
}

class _UpdateProgress extends StatelessWidget {
  const _UpdateProgress({required this.state});

  final UpdateInstallState state;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final bool failed = state.phase == UpdatePhase.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (state.isBusy)
          LinearProgressIndicator(
            value: state.progress,
            minHeight: 3,
            borderRadius: AppRadius.all(AppRadius.xl),
          ),
        if (state.isBusy) const SizedBox(height: AppSpacing.sm),
        Text(
          failed
              ? '${context.t('Automatic update failed')}: ${context.t(state.error ?? 'Unknown error')}'
              : _updateStatusLabel(context, state),
          maxLines: failed ? 3 : 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: failed
                ? Theme.of(context).colorScheme.error
                : palette.textSecondaryColor,
          ),
        ),
      ],
    );
  }
}

String _updateStatusLabel(BuildContext context, UpdateInstallState state) {
  return switch (state.phase) {
    UpdatePhase.downloading => context.t('Downloading update'),
    UpdatePhase.preparing => context.t('Preparing update'),
    UpdatePhase.ready => context.t('Ready to install'),
    UpdatePhase.restarting => context.t('Restarting to finish update'),
    UpdatePhase.failed => context.t('Automatic update failed'),
    UpdatePhase.idle => '',
  };
}
