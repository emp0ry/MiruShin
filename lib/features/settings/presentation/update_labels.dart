import 'package:flutter/widgets.dart';

import '../../../app/localization/app_localizations.dart';
import '../application/update_install_controller.dart';

String apkDownloadHint(BuildContext context, int bytes) => context.tf(
  'Download {size} MB and confirm installation in Android.',
  {'size': (bytes / 1000000).ceil()},
);

String updateButtonLabel(
  BuildContext context,
  UpdateInstallState state, {
  required bool automaticUpdate,
}) {
  return switch (state.phase) {
    UpdatePhase.downloading =>
      state.progress == null
          ? context.t('Downloading update')
          : '${(state.progress! * 100).round()}%',
    UpdatePhase.preparing => context.t('Preparing update'),
    UpdatePhase.ready => context.t('Install'),
    UpdatePhase.restarting => context.t('Restarting'),
    UpdatePhase.failed => context.t('Retry'),
    UpdatePhase.idle => context.t(automaticUpdate ? 'Update' : 'Download'),
  };
}
