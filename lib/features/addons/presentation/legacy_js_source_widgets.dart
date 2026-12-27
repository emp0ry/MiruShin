import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../application/addon_capabilities.dart';
import '../application/legacy_js_source_providers.dart';
import '../application/legacy_reader_policy.dart';
import '../domain/legacy_js_models.dart';
import 'addon_artwork.dart';
import 'legacy_js_message.dart';
import 'source_selection_widgets.dart';

class SourceLanguagePriorityRow extends StatelessWidget {
  const SourceLanguagePriorityRow({
    super.key,
    required this.languages,
    required this.onMove,
    required this.onToggle,
  });

  final List<String> languages;
  final void Function(String code, int direction) onMove;
  final void Function(String code) onToggle;

  @override
  Widget build(BuildContext context) {
    final List<LegacyJsSearchLanguage> all = LegacyJsSearchLanguage.supported;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          context.t('Search language priority'),
          style: Theme.of(context).textTheme.labelMedium,
        ),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final (index, code) in languages.indexed)
              Material(
                color: Color.alphaBlend(
                  scheme.primary.withValues(alpha: 0.13),
                  scheme.surface,
                ),
                borderRadius: AppRadius.all(AppRadius.md),
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                    start: AppSpacing.md,
                    end: languages.length > 1 ? AppSpacing.xs : AppSpacing.md,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.sm,
                        ),
                        child: Text(
                          '${index + 1}. ${LegacyJsSearchLanguage.byCode(code).name}',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                      if (index > 0)
                        _priorityButton(
                          context,
                          'Increase priority',
                          Icons.arrow_left_rounded,
                          () => onMove(code, -1),
                        ),
                      if (index < languages.length - 1)
                        _priorityButton(
                          context,
                          'Decrease priority',
                          Icons.arrow_right_rounded,
                          () => onMove(code, 1),
                        ),
                      if (languages.length > 1)
                        _priorityButton(
                          context,
                          'Remove',
                          Icons.close_rounded,
                          () => onToggle(code),
                        ),
                    ],
                  ),
                ),
              ),
            for (final lang in all)
              if (!languages.contains(lang.code))
                ActionChip(
                  avatar: const Icon(Icons.add_rounded, size: 16),
                  label: Text(lang.name),
                  labelStyle: Theme.of(
                    context,
                  ).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
                  side: BorderSide.none,
                  backgroundColor: scheme.surface,
                  onPressed: () => onToggle(lang.code),
                ),
          ],
        ),
      ],
    );
  }

  Widget _priorityButton(
    BuildContext context,
    String label,
    IconData icon,
    VoidCallback onPressed,
  ) {
    return IconButton(
      style: IconButton.styleFrom(
        minimumSize: const Size.square(32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      tooltip: context.t(label),
      onPressed: onPressed,
      icon: Icon(icon, size: 17),
    );
  }
}

// Per-addon widget that watches its own provider so results stream in independently.
class LegacyJsAddonSearchRow extends ConsumerWidget {
  const LegacyJsAddonSearchRow({
    super.key,
    required this.addon,
    required this.request,
    required this.showMore,
    required this.onToggleMore,
    required this.onResultTapped,
    required this.onCustomSearch,
    this.selectedHref,
  });

  final LegacyJsInstalledAddon addon;
  final LegacyJsSourceSearchRequest request;
  final bool showMore;
  final String? selectedHref;
  final VoidCallback onToggleMore;
  final ValueChanged<LegacyJsSearchResult> onResultTapped;
  final ValueChanged<String> onCustomSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reading = isReadingMedia(request.media);
    final search = reading
        ? legacyJsReaderSearchProvider(request)
        : legacyJsSourceSearchProvider(request);
    final async = ref.watch(search);
    void retry() => ref.invalidate(search);

    return async.when(
      skipLoadingOnRefresh: false,
      loading: () => Row(
        children: <Widget>[
          AddonLogo(url: addon.manifest.iconUrl),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              addon.manifest.sourceName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          const SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ],
      ),
      error: (Object error, _) => _AddonEmptyRow(
        addonName: addon.manifest.sourceName,
        iconUrl: addon.manifest.iconUrl,
        error: error.toString(),
        onRetry: retry,
        onCustomSearch: onCustomSearch,
      ),
      data: (LegacyJsSourceSearchBundle bundle) {
        if (bundle.results.isEmpty && bundle.errors.isNotEmpty) {
          return _AddonEmptyRow(
            addonName: addon.manifest.sourceName,
            iconUrl: addon.manifest.iconUrl,
            error: bundle.errors.first.message,
            onRetry: retry,
            onCustomSearch: onCustomSearch,
          );
        }
        if (bundle.results.isEmpty) {
          return _AddonEmptyRow(
            addonName: addon.manifest.sourceName,
            iconUrl: addon.manifest.iconUrl,
            onCustomSearch: onCustomSearch,
          );
        }
        return LegacyJsResultGroup(
          reading: reading,
          hideCovers: reading && hideWebReaderCovers(addon),
          addonName: addon.manifest.sourceName,
          iconUrl: addon.manifest.iconUrl,
          results: bundle.results,
          showMore: showMore,
          selectedHref: selectedHref,
          onToggleMore: onToggleMore,
          onResultTapped: onResultTapped,
          onCustomSearch: onCustomSearch,
        );
      },
    );
  }
}

class _AddonEmptyRow extends StatelessWidget {
  const _AddonEmptyRow({
    required this.addonName,
    required this.iconUrl,
    required this.onCustomSearch,
    this.error,
    this.onRetry,
  });
  final String addonName;
  final String iconUrl;
  final String? error;
  final VoidCallback? onRetry;
  final ValueChanged<String> onCustomSearch;

  @override
  Widget build(BuildContext context) => AddonSearchHeader(
    name: addonName,
    iconUrl: iconUrl,
    onSearch: onCustomSearch,
    onRetry: onRetry,
    status: error == null
        ? context.t('No results')
        : legacyJsMessage(context, error!),
  );
}

class LegacyJsResultGroup extends StatelessWidget {
  const LegacyJsResultGroup({
    super.key,
    required this.reading,
    this.hideCovers = false,
    required this.addonName,
    required this.iconUrl,
    required this.results,
    required this.showMore,
    required this.onToggleMore,
    required this.onResultTapped,
    required this.onCustomSearch,
    this.selectedHref,
  });

  static String? _subtitle(Object? text) =>
      text is String && text.isNotEmpty && text.length <= 160 ? text : null;

  static const _defaultMax = 5;
  final bool reading;
  final bool hideCovers;
  final String addonName;
  final String iconUrl;
  final List<LegacyJsSearchResult> results;
  final bool showMore;
  final String? selectedHref;
  final VoidCallback onToggleMore;
  final ValueChanged<LegacyJsSearchResult> onResultTapped;
  final ValueChanged<String> onCustomSearch;

  @override
  Widget build(BuildContext context) {
    final List<LegacyJsSearchResult> visible = showMore
        ? results
        : results.take(_defaultMax).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AddonSearchHeader(
          name: addonName,
          iconUrl: iconUrl,
          onSearch: onCustomSearch,
        ),
        const SizedBox(height: AppSpacing.sm),
        ...visible.map(
          (LegacyJsSearchResult result) => SourceResultTile(
            title: result.title,
            image: hideCovers
                ? ''
                : reading
                ? webAddonIconUrl(result.image)
                : result.image,
            readerCover: reading,
            subtitle: reading ? _subtitle(result.raw['subtitle']) : null,
            score: result.score,
            languageCode: result.languageCode,
            selected: selectedHref == result.href,
            onTap: () => onResultTapped(result),
          ),
        ),
        if (results.length > _defaultMax) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          TextButton.icon(
            onPressed: onToggleMore,
            icon: Icon(
              showMore ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            ),
            label: Text(
              showMore
                  ? context.t('Show less')
                  : context.tf('Show {count} more', <String, Object?>{
                      'count': results.length - _defaultMax,
                    }),
            ),
          ),
        ],
      ],
    );
  }
}
