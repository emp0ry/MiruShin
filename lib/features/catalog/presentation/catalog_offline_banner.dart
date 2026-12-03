import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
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
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                notice.isLocalFailure
                    ? Icons.sync_problem_rounded
                    : notice.usingCache || notice.fallbackSourceName != null
                    ? Icons.cloud_sync_rounded
                    : Icons.cloud_off_rounded,
                color: hasCatalog ? foreground : colorScheme.error,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      strings?.tf(notice.titleKey, params) ?? notice.title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      strings?.tf(notice.messageKey, params) ?? notice.message,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: palette.textSecondaryColor,
                      ),
                    ),
                    if (notice.isLocalFailure &&
                        notice.detail != null) ...<Widget>[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        notice.detail!,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: palette.textMutedColor,
                        ),
                      ),
                    ],
                    if (!notice.isLocalFailure &&
                        (notice.isAniList || notice.detail != null))
                      Wrap(
                        spacing: AppSpacing.sm,
                        children: [
                          if (notice.isAniList)
                            TextButton.icon(
                              onPressed: () => launchUrl(
                                _aniListDiscordUri,
                                mode: LaunchMode.externalApplication,
                              ),
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 16,
                              ),
                              label: const Text('AniList Discord'),
                            ),
                          if (notice.detail case final String detail)
                            TextButton(
                              onPressed: () => showDialog<void>(
                                context: context,
                                builder: (dialogContext) => AlertDialog(
                                  title: Text(
                                    strings?.t('Diagnostics') ?? 'Diagnostics',
                                  ),
                                  content: SelectableText(
                                    strings?.t(detail) ?? detail,
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(dialogContext),
                                      child: Text(
                                        MaterialLocalizations.of(
                                          dialogContext,
                                        ).closeButtonLabel,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              child: Text(
                                strings?.t('Diagnostics') ?? 'Diagnostics',
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey<String>('catalog-offline-banner-dismiss'),
                onPressed: () => ref.read(provider.notifier).dismiss(notice),
                tooltip: strings?.t('Dismiss') ?? 'Dismiss',
                icon: const Icon(Icons.close_rounded, size: 18),
                color: foreground,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
