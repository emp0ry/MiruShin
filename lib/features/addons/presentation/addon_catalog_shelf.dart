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
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/portable_journal.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_display_priority.dart';
import '../application/addon_reader_resume.dart';
import '../application/legacy_addon_access.dart';
import '../application/sora_addons_provider.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import 'addon_catalog_page.dart';
import 'network_source_row.dart';
import 'sora_reader_page.dart';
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
                      (key.query.isNotEmpty ||
                          addon.rating.index < AddonRating.sexualized.index) &&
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
    final content = ref.watch(metadataContentPolicyProvider);
    if (!content.allowsInstalledAddonSources(item)) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Text(context.t('Reading stopped due to content settings.')),
        ),
      );
    }
    final installed = ref.watch(universalAddonsProvider);
    final priority =
        ref.watch(addonDisplayPriorityProvider).value ?? const <String>[];
    final hint = ref
        .watch(mirushinIdProvider)
        ?.preferredSource(resumeKey(item.type, item.externalIds));
    final sources = preferInstalledSource(
      orderAddonEntries({
        for (final addon in installed.value ?? const <NetworkAddon>[])
          if (addon.readingTypes.any(addon.canRead) &&
              AddonContentPolicy.fromPolicy(
                content,
              ).allowsTransport([addon.rating]))
            'network:${addon.key}': addon,
      }, priority),
      hint,
    );
    final consent = ref.watch(legacyAddonAccessProvider);
    final access = consent.value;
    // Extended readers do not depend on the Legacy Sora store.
    final legacy = access != null && access.addonIds.any(access.allows)
        ? ref.watch(soraAddonsProvider)
        : const SoraAddonsState(loading: false);
    final loading = installed.isLoading || consent.isLoading || legacy.loading;
    final readers = orderAddonEntries({
      for (final addon in legacy.enabledOrdered)
        if (access?.allows(addon.id) == true &&
            canBrowseSoraReader(addon, content))
          'legacy:${addon.id}': addon,
    }, priority);
    final matches = _tab == 0 && isReadingMedia(item)
        ? verifiedReadingSources(ref, item, sources)
        : const <NetworkTitle>[];
    final selected = _selected;
    final selectedAvailable =
        selected != null &&
        sources.any(
          (addon) =>
              selected.availableFrom(addon) &&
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
                        if (loading) const LinearProgressIndicator(),
                        if (!loading &&
                            ((sources.isEmpty && readers.isEmpty) ||
                                !isReadingMedia(item)))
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
                          for (final addon in readers)
                            ListTile(
                              leading: const Icon(Icons.menu_book_outlined),
                              title: Text(addon.manifest.sourceName),
                              subtitle: Text(context.t('Legacy Sora')),
                              trailing: const Icon(Icons.search),
                              onTap: () =>
                                  openSoraReader(context, addon, item: item),
                            ),
                          if (matches.length > 1)
                            ListTile(
                              title: Text(context.t('Automatic')),
                              leading: const Icon(Icons.auto_awesome_rounded),
                              onTap: () => _pick(matches.first),
                            ),
                          for (final addon in sources)
                            Padding(
                              padding: const EdgeInsets.only(
                                bottom: AppSpacing.md,
                              ),
                              child: NetworkSourceRow(
                                key: ValueKey((addon.key, addon.url, item.id)),
                                addon: addon,
                                item: item,
                                selected: selected?.addon.key == addon.key,
                                selectedId: selected?.media.id,
                                onPick: (match) {
                                  if (match != null) _pick(match);
                                },
                                onBrowse: () =>
                                    Navigator.of(context).push<void>(
                                      MaterialPageRoute(
                                        builder: (_) => AddonCatalogPage(
                                          addon: addon,
                                          libraryManga: item,
                                          readingOnly: true,
                                        ),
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
