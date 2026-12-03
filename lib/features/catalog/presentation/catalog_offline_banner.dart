import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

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
    final foreground = hasCatalog
        ? colorScheme.onSurface
        : colorScheme.onErrorContainer;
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
              : colorScheme.errorContainer.withValues(alpha: 0.64),
          borderRadius: AppRadius.all(AppRadius.lg),
          border: Border.all(
            color: hasCatalog
                ? palette.borderColor
                : colorScheme.error.withValues(alpha: 0.26),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              IconButton(
                key: const ValueKey<String>('catalog-offline-banner-dismiss'),
                onPressed: () => ref.read(provider.notifier).dismiss(notice),
                icon: const Icon(Icons.close_rounded, size: 18),
                tooltip: 'Dismiss',
                color: foreground,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 24,
                  height: 24,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Icon(
                notice.isLocalFailure
                    ? Icons.sync_problem_rounded
                    : notice.usingCache || notice.fallbackSourceName != null
                    ? Icons.cloud_sync_rounded
                    : Icons.cloud_off_rounded,
                color: foreground,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      notice.title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      notice.message,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: palette.textSecondaryColor,
                      ),
                    ),
                    if (notice.detail != null) ...<Widget>[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        notice.detail!,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: palette.textMutedColor,
                        ),
                      ),
                    ],
                    if (notice.isAniList && !notice.isLocalFailure) ...<Widget>[
                      const SizedBox(height: AppSpacing.sm),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () => launchUrl(
                            _aniListDiscordUri,
                            mode: LaunchMode.externalApplication,
                          ),
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: const Text('AniList Discord'),
                          style: TextButton.styleFrom(
                            foregroundColor: foreground,
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.sm,
                              vertical: AppSpacing.xs,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
