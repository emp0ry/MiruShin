import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/section_header.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/portable_journal.dart';
import '../../settings/application/content_safety_preferences.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_display_priority.dart';
import '../application/addon_reader_resume.dart';
import '../application/legacy_addon_access.dart';
import '../application/sora_addons_provider.dart';
import '../application/sora_source_providers.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../domain/sora_models.dart';
import '../domain/sora_reader.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import 'addon_catalog_page.dart';
import 'addon_help.dart';
import 'network_source_row.dart';
import 'sora_reader_page.dart';
import 'sora_source_widgets.dart';
import 'source_artwork_stub.dart'
    if (dart.library.js_interop) 'source_artwork_web.dart'
    show readerArtworkLayer;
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

SoraInstalledAddon? availableReader(WidgetRef ref, AddonReaderResume? reading) {
  if (reading == null ||
      reading.type != 'sora-reader' ||
      reading.rating == null) {
    return null;
  }
  final content = ref.watch(metadataContentPolicyProvider);
  if (!AddonContentPolicy.fromPolicy(
        content,
      ).allows([AddonContentPolicy.rating(reading.rating)]) ||
      ref.watch(legacyAddonAccessProvider).value?.allows(reading.addon) !=
          true) {
    return null;
  }
  final addon = ref.watch(soraAddonsProvider).byId(reading.addon);
  return addon != null && canBrowseSoraReader(addon, content) ? addon : null;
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
    final sora = availableReader(ref, reading);
    if (sora != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: AppSpacing.xl),
          SectionHeader(title: context.t('Continue reading')),
          ListTile(
            title: Text(reading.title),
            subtitle: Text(sora.manifest.sourceName),
            leading: const Icon(Icons.menu_book_outlined),
            onTap: () => openSoraReader(context, sora, resume: reading),
          ),
        ],
      );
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
                libraryManga: reading.library,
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
  ({SoraInstalledAddon addon, SoraSearchResult match})? _reader;
  final _expanded = <String>{};
  final _queries = <String, String>{};
  int _tab = 0;

  @override
  void didUpdateWidget(LibraryAddonReadingSourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id == widget.item.id) return;
    _selected = null;
    _reader = null;
    _expanded.clear();
    _queries.clear();
    _tab = 0;
  }

  void _pick(AddonCatalogResult result) => setState(() {
    _reader = null;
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
    final checking =
        legacy.enabledOrdered.isNotEmpty &&
        ref.watch(contentSafetyPreferencesProvider).isLoading;
    final loading =
        installed.isLoading || consent.isLoading || legacy.loading || checking;
    final readers = orderAddonEntries({
      for (final addon in legacy.enabledOrdered)
        if (!checking &&
            access?.allows(addon.id) == true &&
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
    final reader = _reader;
    final readerAvailable =
        reader != null &&
        readers.any(
          (a) =>
              a.id == reader.addon.id && a.updatedAt == reader.addon.updatedAt,
        ) &&
        validReaderMatch(reader.match, AddonContentPolicy.fromPolicy(content));
    final hasSelection = selectedAvailable || readerAvailable;
    final showChapters = hasSelection && _tab == 1;
    final languages = !showChapters && readers.isNotEmpty
        ? ref.watch(soraSourceLanguagesProvider)
        : const <String>[];
    final rows = orderAddonEntries<Widget>(
      {
        for (final addon in sources)
          'network:${addon.key}': NetworkSourceRow(
            key: ValueKey((addon.key, addon.url, item.id)),
            addon: addon,
            item: item,
            selected: selected?.addon.key == addon.key,
            selectedId: selected?.media.id,
            onPick: (match) {
              if (match != null) _pick(match);
            },
            onBrowse: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => AddonCatalogPage(
                  addon: addon,
                  libraryManga: item,
                  readingOnly: true,
                ),
              ),
            ),
          ),
        if (languages.isNotEmpty)
          for (final addon in readers)
            'legacy:${addon.id}': SoraAddonSearchRow(
              key: ValueKey((addon.id, addon.updatedAt, item.id)),
              addon: addon,
              request: SoraSourceSearchRequest(
                media: item,
                languageCodes: languages,
                addonId: addon.id,
                customQuery: _queries[addon.id],
              ),
              showMore: _expanded.contains(addon.id),
              selectedHref: readerAvailable && reader.addon.id == addon.id
                  ? reader.match.href
                  : null,
              onToggleMore: () => setState(() {
                if (!_expanded.remove(addon.id)) _expanded.add(addon.id);
              }),
              onCustomSearch: (query) => setState(() {
                _queries[addon.id] = query;
                _expanded.remove(addon.id);
              }),
              onResultTapped: (result) => setState(() {
                _selected = null;
                _reader = (addon: addon, match: result);
                _tab = 1;
              }),
            ),
      },
      [
        if (hint != null &&
            sources.where((a) => a.sourceHint == hint).length == 1)
          'network:${sources.first.key}',
        ...priority,
      ],
    );
    return Scaffold(
      body: AdaptivePage(
        maxWidth: 930,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SourceMediaHeader(item: item),
            const SizedBox(height: AppSpacing.lg),
            SourceSelectionTabs(
              selectedTab: showChapters ? 1 : 0,
              hasEpisodes: hasSelection,
              reading: true,
              onTabSelected: (tab) => setState(() => _tab = tab),
            ),
            const SizedBox(height: AppSpacing.lg),
            Expanded(
              child: showChapters && readerAvailable
                  ? SoraChapterPicker(
                      key: ValueKey((
                        reader.addon.id,
                        reader.addon.updatedAt,
                        reader.match.href,
                      )),
                      addon: reader.addon,
                      item: item,
                      match: reader.match,
                      onFindSources: () => setState(() => _tab = 0),
                    )
                  : showChapters && selectedAvailable
                  ? AddonTitlePage(
                      key: ValueKey((selected.addon.key, selected.media.id)),
                      addon: selected.addon,
                      preview: selected.media,
                      extended: selected.extended,
                      libraryManga: item,
                      embedded: true,
                    )
                  : SingleChildScrollView(
                      child: readerArtworkLayer(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (loading ||
                                (readers.isNotEmpty && languages.isEmpty))
                              const LinearProgressIndicator(),
                            if (!loading &&
                                ((sources.isEmpty && readers.isEmpty) ||
                                    !isReadingMedia(item)))
                              NeutralPlaceholder(
                                title: context.t(
                                  'No compatible reading addons installed.',
                                ),
                                message: context.t(
                                  'Install an addon to search for sources.',
                                ),
                                icon: Icons.extension_off_rounded,
                                action: Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: AppSpacing.sm,
                                  children: [
                                    FilledButton.tonalIcon(
                                      onPressed: () =>
                                          context.go(AppRoutes.addons),
                                      icon: const Icon(Icons.extension_rounded),
                                      label: Text(context.t('Manage addons')),
                                    ),
                                    const AddonHelpButton(),
                                  ],
                                ),
                              )
                            else ...[
                              if (languages.isNotEmpty) ...[
                                SourceLanguagePriorityRow(
                                  languages: languages,
                                  onMove: ref
                                      .read(
                                        soraSourceLanguagesProvider.notifier,
                                      )
                                      .move,
                                  onToggle: ref
                                      .read(
                                        soraSourceLanguagesProvider.notifier,
                                      )
                                      .toggle,
                                ),
                                const SizedBox(height: AppSpacing.md),
                              ],
                              if (matches.length > 1) ...[
                                SourceSelectionTile(
                                  selected: false,
                                  onTap: () => _pick(matches.first),
                                  child: ListTile(
                                    title: Text(context.t('Automatic')),
                                    leading: const Icon(
                                      Icons.auto_awesome_rounded,
                                    ),
                                    trailing: const Icon(
                                      Icons.chevron_right_rounded,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.md),
                              ],
                              for (final row in rows) ...[
                                row,
                                const SizedBox(height: AppSpacing.md),
                              ],
                            ],
                          ],
                        ),
                      ),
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
