import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/section_header.dart';
import '../../../shared/models/media_item.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/media_identity.dart';
import 'addon_catalog_page.dart';

typedef _CatalogResult = ({
  NetworkAddon addon,
  AddonMedia media,
  bool extended,
});

final _catalogResults = FutureProvider.autoDispose
    .family<List<_CatalogResult>, ({String query, bool comicsOnly})>((
      ref,
      key,
    ) async {
      final List<NetworkAddon> addons =
          ref.watch(universalAddonsProvider).value ?? const [];
      final protocol = ref.watch(addonProtocolProvider);
      final AddonCancellation cancellation = AddonCancellation();
      ref.onDispose(cancellation.cancel);
      if (key.query.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        cancellation.check();
      }
      final candidates =
          [
                for (final NetworkAddon addon in addons)
                  if (addon.enabled &&
                      AddonContentPolicy.current.allows([addon.rating])) ...[
                    if (!key.comicsOnly)
                      for (final AddonCatalog catalog
                          in addon.manifest.catalogs)
                        (addon: addon, catalog: catalog, extended: false),
                    for (final AddonCatalog catalog
                        in addon.capabilities?.catalogs ??
                            const <AddonCatalog>[])
                      if (!key.comicsOnly ||
                          const {
                            'manga',
                            'manhwa',
                            'manhua',
                          }.contains(catalog.type))
                        (addon: addon, catalog: catalog, extended: true),
                  ],
              ]
              .where((candidate) {
                final Map<String, CatalogExtra> extras =
                    candidate.catalog.extras;
                return (key.query.isEmpty || extras.containsKey('search')) &&
                    !extras.entries.any(
                      (entry) =>
                          entry.value.required &&
                          (entry.key != 'search' || key.query.isEmpty),
                    );
              })
              .take(6);

      final pages = await Future.wait([
        for (final candidate in candidates)
          () async {
            try {
              final List<AddonMedia> results =
                  await AddonLibrary(
                    protocol,
                    candidate.addon,
                    cancellation,
                  ).catalog(
                    candidate.catalog,
                    extended: candidate.extended,
                    extras: {if (key.query.isNotEmpty) 'search': key.query},
                  );
              return [
                for (final AddonMedia media in results.take(
                  key.comicsOnly ? 40 : 6,
                ))
                  (
                    addon: candidate.addon,
                    media: media,
                    extended: candidate.extended,
                  ),
              ];
            } on AddonException {
              return const <_CatalogResult>[];
            }
          }(),
      ]);
      cancellation.check();
      final Set<(String, String, String)> seen = {};
      return [
        for (final List<_CatalogResult> page in pages)
          for (final _CatalogResult result in page)
            if (seen.add((
              result.addon.key,
              result.media.type,
              result.media.id,
            )))
              result,
      ];
    });

class AddonCatalogShelf extends ConsumerWidget {
  const AddonCatalogShelf({super.key, this.query = ''});

  final String query;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String search = query.trim();
    if (search.length == 1 || search.length > 256) {
      return const SizedBox.shrink();
    }
    final List<_CatalogResult> entries =
        ref.watch(_catalogResults((query: search, comicsOnly: false))).value ??
        const [];
    if (entries.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.xl),
        SectionHeader(
          title: context.t(
            search.isEmpty ? 'Addon catalogs' : 'Addon search results',
          ),
        ),
        for (final _CatalogResult entry in entries.take(12))
          _CatalogTile(result: entry),
      ],
    );
  }
}

class LibraryAddonReaderButton extends ConsumerWidget {
  const LibraryAddonReaderButton({super.key, required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final addons =
        ref.watch(universalAddonsProvider).value ?? const <NetworkAddon>[];
    if (!addons.any(
      (addon) => addon.enabled && addon.capabilities?.versions['reader'] == 1,
    )) {
      return const SizedBox.shrink();
    }
    return OutlinedButton.icon(
      icon: const Icon(Icons.menu_book_outlined),
      label: Text(context.t('Find chapters in addons')),
      onPressed: () => Navigator.of(context).push<void>(
        MaterialPageRoute<void>(builder: (_) => _LinkedReaderPage(item: item)),
      ),
    );
  }
}

class _LinkedReaderPage extends ConsumerWidget {
  const _LinkedReaderPage({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(
      _catalogResults((query: item.title, comicsOnly: true)),
    );
    final MediaIdentity established = MediaIdentity(
      establishedAddonIds(item),
      scope: 'library',
      id: item.id,
    );
    final List<_CatalogResult> matches = [
      for (final _CatalogResult entry
          in result.value ?? const <_CatalogResult>[])
        if (entry.addon.capabilities?.versions['reader'] == 1 &&
            established.matches(
              MediaIdentity(
                entry.media.externalIds,
                scope: entry.addon.key,
                id: entry.media.id,
              ),
            ))
          entry,
    ];
    return Scaffold(
      appBar: AppBar(title: Text(item.title)),
      body: SafeArea(
        child: result.isLoading
            ? const Center(child: CircularProgressIndicator())
            : matches.isEmpty
            ? Center(
                child: Text(
                  context.t('No verified chapter sources for this title.'),
                ),
              )
            : ListView(
                children: [
                  for (final _CatalogResult entry in matches)
                    _CatalogTile(result: entry),
                ],
              ),
      ),
    );
  }
}

class _CatalogTile extends StatelessWidget {
  const _CatalogTile({required this.result});

  final _CatalogResult result;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(result.media.title),
    subtitle: Text(result.addon.manifest.name),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () => Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AddonTitlePage(
          addon: result.addon,
          preview: result.media,
          extended: result.extended,
        ),
      ),
    ),
  );
}
