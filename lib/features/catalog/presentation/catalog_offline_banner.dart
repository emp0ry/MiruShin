import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/icons/mingcute_icons.dart';
import '../application/catalog_mode.dart';
import '../application/catalog_status.dart';

final Uri _aniListDiscordUri = Uri.parse('https://discord.com/invite/anilist');

class CatalogOfflineBanner extends ConsumerWidget {
  const CatalogOfflineBanner({
    this.horizontalInset = 0,
    this.noticeProvider,
    super.key,
  });

  /// Board and Discovery already inherit page padding from [AdaptivePage].
  /// Standalone placements such as Library can opt into the same side inset.
  final double horizontalInset;
  final NotifierProvider<CatalogOfflineNoticeController, CatalogOfflineNotice?>?
  noticeProvider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = noticeProvider ?? catalogOfflineNoticeProvider;
    final CatalogOfflineNotice? notice = ref.watch(provider);
    final CatalogMode mode = ref.watch(catalogModeProvider);
    if (notice == null || notice.mode != mode) {
      return const SizedBox.shrink();
    }

    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final hasCatalog = notice.usingCache || notice.fallbackSourceName != null;
    final foreground = colorScheme.onSurface;
    final strings = Localizations.of<AppLocalizations>(
      context,
      AppLocalizations,
    );
    final params = {
      'source': notice.sourceName,
      'fallback': notice.fallbackSourceName,
    };
    final title = strings?.tf(notice.titleKey, params) ?? notice.title;
    final message = strings?.tf(notice.messageKey, params) ?? notice.message;
    final detailsLabel = strings?.t('More details') ?? 'More details';

    void showDetails() {
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message),
              if (notice.detail case final String detail) ...[
                const SizedBox(height: AppSpacing.md),
                SelectableText(
                  strings?.t(detail) ?? detail,
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
              ],
            ],
          ),
          actions: [
            if (notice.isAniList && !notice.isLocalFailure)
              TextButton.icon(
                onPressed: () => launchUrl(
                  _aniListDiscordUri,
                  mode: LaunchMode.externalApplication,
                ),
                icon: const Icon(MingCuteIcons.externalLink, size: 16),
                label: const Text('AniList Discord'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(
                MaterialLocalizations.of(dialogContext).closeButtonLabel,
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      key: const ValueKey<String>('catalog-offline-banner-padding'),
      padding: EdgeInsets.only(
        left: horizontalInset,
        right: horizontalInset,
        bottom: AppSpacing.lg,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: hasCatalog
              ? palette.surfaceSoftColor
              : Color.alphaBlend(
                  colorScheme.error.withValues(alpha: 0.07),
                  palette.surfaceSoftColor,
                ),
          borderRadius: AppRadius.all(AppRadius.lg),
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                hint: detailsLabel,
                child: InkWell(
                  borderRadius: AppRadius.all(AppRadius.lg),
                  onTap: showDetails,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      AppSpacing.md,
                      AppSpacing.sm,
                      0,
                      AppSpacing.sm,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          notice.isLocalFailure
                              ? MingCuteIcons.cloudAlert
                              : MingCuteIcons.cloudOff,
                          size: 18,
                          color: hasCatalog
                              ? palette.textSecondaryColor
                              : colorScheme.error,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            !notice.isLocalFailure &&
                                    notice.fallbackSourceName != null
                                ? message
                                : title,
                            style: Theme.of(
                              context,
                            ).textTheme.bodySmall?.copyWith(color: foreground),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Icon(
                          MingCuteIcons.right,
                          size: 17,
                          color: palette.textSecondaryColor,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey<String>('catalog-offline-banner-dismiss'),
              onPressed: () => ref.read(provider.notifier).dismiss(notice),
              tooltip: strings?.t('Dismiss') ?? 'Dismiss',
              icon: const Icon(MingCuteIcons.close, size: 17),
              color: palette.textSecondaryColor,
            ),
          ],
        ),
      ),
    );
  }
}
