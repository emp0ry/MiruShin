import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/section_header.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_display_priority.dart';
import '../application/addon_reader_resume.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/media_identity.dart';
import 'addon_catalog_page.dart';
import 'source_selection_widgets.dart';

typedef AddonCatalogResult = ({
  NetworkAddon addon,
  AddonMedia media,
  bool extended,
});

final addonCatalogResultsProvider = StreamProvider.autoDispose
    .family<List<AddonCatalogResult>, ({String query, bool comicsOnly})>((
      ref,
      key,
    ) {
      final List<NetworkAddon> addons =
          ref.watch(universalAddonsProvider).value ?? const [];
      final protocol = ref.watch(addonProtocolProvider);
      final policy = AddonContentPolicy.fromPolicy(
        ref.watch(metadataContentPolicyProvider),
      );
      final AddonCancellation cancellation = AddonCancellation();
      ref.onDispose(cancellation.cancel);
      final candidates =
          [
                for (final NetworkAddon addon in addons)
                  if (addon.enabled &&
                      policy.allowsTransport([addon.rating])) ...[
                    if (!key.comicsOnly)
                      for (final AddonCatalog catalog
                          in addon.manifest.catalogs)
                        (addon: addon, catalog: catalog, extended: false),
                    for (final AddonCatalog catalog
                        in addon.capabilities?.catalogs ??
                            const <AddonCatalog>[])
                      if (!key.comicsOnly || addon.canRead(catalog.type))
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

      return Stream<List<AddonCatalogResult>>.multi((controller) {
        final pages = <int, List<AddonCatalogResult>>{};
        controller.onCancel = cancellation.cancel;
        final ordered = candidates.toList();
        Future<void> fetchAll() async {
          if (key.query.isNotEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 300));
          }
          if (cancellation.isCancelled) return;
          await Future.wait([
            for (final (index, candidate) in ordered.indexed)
              () async {
                try {
                  final results =
                      await AddonLibrary(
                        protocol,
                        candidate.addon,
                        cancellation,
                        policy: policy,
                      ).catalog(
                        candidate.catalog,
                        extended: candidate.extended,
                        extras: {if (key.query.isNotEmpty) 'search': key.query},
                      );
                  if (results.isEmpty || cancellation.isCancelled) return;
                  pages[index] = [
                    for (final media in results.take(key.comicsOnly ? 40 : 6))
                      (
                        addon: candidate.addon,
                        media: media,
                        extended: candidate.extended,
                      ),
                  ];
                  final seen = <(String, String, String)>{};
                  controller.add([
                    for (var page = 0; page < ordered.length; page++)
                      for (final entry
                          in pages[page] ?? const <AddonCatalogResult>[])
                        if (seen.add((
                          entry.addon.key,
                          entry.media.type,
                          entry.media.id,
                        )))
                          entry,
                  ]);
                } on AddonException {
                  // A failed catalog is independent of the other results.
                }
              }(),
          ]);
          if (cancellation.isCancelled) return;
          if (pages.isEmpty) controller.add(const []);
          await controller.close();
        }

        unawaited(fetchAll());
      });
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
    final policy = AddonContentPolicy.fromPolicy(
      ref.watch(metadataContentPolicyProvider),
    );
    final List<AddonCatalogResult> entries =
        (ref
                    .watch(
                      addonCatalogResultsProvider((
                        query: search,
                        comicsOnly: false,
                      )),
                    )
                    .value ??
                const <AddonCatalogResult>[])
            .where(
              (entry) =>
                  policy.allows([entry.media.rating]) &&
                  policy.allowsTransport([entry.addon.rating]),
            )
            .toList();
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
        for (final AddonCatalogResult entry in entries.take(12))
          _CatalogTile(result: entry),
      ],
    );
  }
}

class AddonContinueReading extends ConsumerWidget {
  const AddonContinueReading({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reading = ref.watch(lastAddonReadingProvider).value;
    if (reading == null || reading.rating == null) {
      return const SizedBox.shrink();
    }
    final policy = AddonContentPolicy.fromPolicy(
      ref.watch(metadataContentPolicyProvider),
    );
    if (!policy.allows([AddonContentPolicy.rating(reading.rating)])) {
      return const SizedBox.shrink();
    }
    final addons =
        ref.watch(universalAddonsProvider).value ?? const <NetworkAddon>[];
    final addon = addons
        .where(
          (entry) =>
              entry.key == reading.addon &&
              entry.canRead(reading.type) &&
              policy.allowsTransport([entry.rating]),
        )
        .firstOrNull;
    if (addon == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.xl),
        SectionHeader(title: context.t('Continue reading')),
        ListTile(
          title: Text(reading.title),
          subtitle: Text(addon.manifest.name),
          leading: const Icon(Icons.menu_book_outlined),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => AddonTitlePage(
                addon: addon,
                extended: true,
                resumeOnOpen: true,
                preview: AddonMedia({
                  'id': reading.id,
                  'type': reading.type,
                  'name': reading.title,
                  'classification': reading.rating,
                }, expectedType: reading.type),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

Future<void> openLibraryAddonReader(
  BuildContext context,
  MediaItem item, {
  AddonReaderResume? resume,
  NetworkAddon? addon,
}) {
  if (resume != null &&
      addon != null &&
      addon.key == resume.addon &&
      addon.canRead(resume.type)) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AddonTitlePage(
          addon: addon,
          preview: AddonMedia(
            {
              'id': resume.id,
              'type': resume.type,
              'name': resume.title,
              'classification': resume.rating,
            },
            expectedType: resume.type,
            extended: true,
          ),
          extended: true,
          libraryManga: item,
          resumeOnOpen: true,
        ),
      ),
    );
  }
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => LibraryAddonReadingSourcesPage(item: item),
    ),
  );
}

class LibraryAddonReadingSourcesPage extends ConsumerStatefulWidget {
  const LibraryAddonReadingSourcesPage({super.key, required this.item});

  final MediaItem item;

  @override
  ConsumerState<LibraryAddonReadingSourcesPage> createState() =>
      _LibraryAddonReadingSourcesPageState();
}

class _LibraryAddonReadingSourcesPageState
    extends ConsumerState<LibraryAddonReadingSourcesPage> {
  AddonCatalogResult? _selected;
  int _tab = 0;

  void _pick(AddonCatalogResult result) => setState(() {
    _selected = result;
    _tab = 1;
  });

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final installed = ref.watch(universalAddonsProvider);
    final priority =
        ref.watch(addonDisplayPriorityProvider).value ?? const <String>[];
    final sources = orderAddonEntries({
      for (final addon in installed.value ?? const <NetworkAddon>[])
        if (addon.readingTypes.any(addon.canRead) &&
            AddonContentPolicy.current.allows([addon.rating]))
          'network:${addon.key}': addon,
    }, priority);
    final result = ref.watch(
      addonCatalogResultsProvider((query: item.title, comicsOnly: true)),
    );
    final established = MediaIdentity(
      establishedAddonIds(item),
      scope: 'library',
      id: item.id,
    );
    final matches = [
      if (isReadingMedia(item))
        for (final addon in sources)
          for (final entry in result.value ?? const <AddonCatalogResult>[])
            if (entry.addon.key == addon.key &&
                entry.extended &&
                addon.canRead(entry.media.type) &&
                established.matches(
                  MediaIdentity(
                    entry.media.externalIds,
                    scope: addon.key,
                    id: entry.media.id,
                  ),
                ))
              entry,
    ];
    final selected = _selected;
    final selectedAvailable =
        selected != null &&
        sources.any(
          (addon) =>
              addon.key == selected.addon.key &&
              addon.canRead(selected.media.type),
        );
    return Scaffold(
      body: AdaptivePage(
        maxWidth: 930,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SourceMediaHeader(item: item),
                  const SizedBox(height: AppSpacing.md),
                  SourceSelectionTabs(
                    selectedTab: selectedAvailable ? _tab : 0,
                    hasEpisodes: selectedAvailable,
                    reading: true,
                    onTabSelected: (tab) => setState(() => _tab = tab),
                  ),
                ],
              ),
            ),
            Expanded(
              child: selectedAvailable && _tab == 1
                  ? AddonTitlePage(
                      key: ValueKey((selected.addon.key, selected.media.id)),
                      addon: selected.addon,
                      preview: selected.media,
                      extended: selected.extended,
                      libraryManga: item,
                      embedded: true,
                    )
                  : ListView(
                      padding: EdgeInsets.zero,
                      children: [
                        if (installed.isLoading || result.isLoading)
                          const LinearProgressIndicator()
                        else if (sources.isEmpty || !isReadingMedia(item))
                          ListTile(
                            title: Text(
                              context.t(
                                'No compatible reading addons installed.',
                              ),
                            ),
                            trailing: TextButton(
                              onPressed: () => context.go(AppRoutes.addons),
                              child: Text(context.t('Manage addons')),
                            ),
                          )
                        else ...[
                          if (matches.isEmpty)
                            Text(
                              context.t(
                                'No verified chapter sources for this title. Browse a reading addon to find it manually.',
                              ),
                            ),
                          if (matches.length > 1)
                            ListTile(
                              title: Text(context.t('Automatic')),
                              leading: const Icon(Icons.auto_awesome_rounded),
                              onTap: () => _pick(matches.first),
                            ),
                          for (final entry in matches)
                            Padding(
                              padding: const EdgeInsets.only(
                                bottom: AppSpacing.sm,
                              ),
                              child: SourceSelectionTile(
                                selected: identical(entry, selected),
                                onTap: () => _pick(entry),
                                child: ListTile(
                                  leading: const Icon(Icons.menu_book_outlined),
                                  title: Text(entry.addon.manifest.name),
                                  subtitle: Text(entry.media.title),
                                  trailing: const Icon(
                                    Icons.chevron_right_rounded,
                                  ),
                                ),
                              ),
                            ),
                          for (final addon in sources.where(
                            (addon) => !matches.any(
                              (entry) => entry.addon.key == addon.key,
                            ),
                          ))
                            ListTile(
                              leading: const Icon(Icons.menu_book_outlined),
                              title: Text(addon.manifest.name),
                              subtitle: Text(
                                context.t('Browse reading catalog'),
                              ),
                              onTap: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => AddonCatalogPage(
                                    addon: addon,
                                    libraryManga: item,
                                    readingOnly: true,
                                  ),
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
    );
  }
}

class _CatalogTile extends StatelessWidget {
  const _CatalogTile({required this.result});

  final AddonCatalogResult result;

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
