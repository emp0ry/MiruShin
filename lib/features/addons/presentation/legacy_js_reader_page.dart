import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/content/content_safety_policy.dart';
import '../../../core/platform/legacy_js_names.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../reader/reader_document.dart';
import '../../reader/reader_repository.dart';
import '../../reader/reader_tracking.dart';
import '../../settings/application/content_safety_preferences.dart';
import '../../watch/application/resume_choice.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_reader_resume.dart';
import '../application/legacy_addon_access.dart';
import '../application/legacy_js_addons_provider.dart';
import '../data/addon_transport.dart';
import '../data/legacy_js_reader_image.dart';
import '../domain/legacy_js_models.dart';
import '../domain/legacy_js_reader.dart';
import '../protocol/addon_protocol.dart';
import 'addon_page_reader.dart';
import 'legacy_js_message.dart';
import 'legacy_js_source_widgets.dart';
import 'source_artwork_stub.dart'
    if (dart.library.js_interop) 'source_artwork_web.dart'
    show readerArtworkLayer;
import 'source_selection_widgets.dart';

bool canBrowseLegacyJsReader(
  LegacyJsInstalledAddon addon,
  ContentSafetyPolicy content,
) =>
    addon.enabled &&
    legacyReadingTypes(addon.manifest).isNotEmpty &&
    readerAllows(AddonContentPolicy.fromPolicy(content), addon.manifest.raw);

// Every pushed route has its own permission check, including a visible page
// while the module is updated, disabled, or removed in another screen.
class _Source {
  const _Source(this.addon, this.item);
  final LegacyJsInstalledAddon addon;
  final MediaItem? item;

  Future<void> open(
    BuildContext context,
    Widget child, {
    LegacyJsSearchResult? result,
    AddonRating? chapter,
  }) => Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute(
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final content = ref.watch(metadataContentPolicyProvider);
          final policy = AddonContentPolicy.fromPolicy(content);
          final installed = ref.watch(legacyJsAddonsProvider).byId(addon.id);
          final consent = ref.watch(legacyAddonAccessProvider).value;
          if (ref.watch(contentSafetyPreferencesProvider).isLoading ||
              installed == null ||
              installed.updatedAt != addon.updatedAt ||
              consent?.allows(addon.id) != true ||
              !canBrowseLegacyJsReader(installed, content) ||
              (item != null && !content.allowsInstalledAddonSources(item!)) ||
              (result != null && !validReaderMatch(result, policy)) ||
              (chapter != null && !policy.allowsTransport([chapter]))) {
            return _stopped(context);
          }
          return child;
        },
      ),
    ),
  );
}

Widget _stopped(BuildContext context) => Scaffold(
  appBar: AppBar(),
  body: Center(
    child: Text(context.t('Reading stopped due to content settings.')),
  ),
);

Future<void> openLegacyJsReader(
  BuildContext context,
  LegacyJsInstalledAddon addon, {
  MediaItem? item,
  AddonReaderResume? resume,
}) {
  final source = _Source(addon, item);
  return source.open(context, _Search(source, resume));
}

Widget _error(BuildContext context, Object? error, VoidCallback retry) =>
    Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              error is LegacyJsAddonException
                  ? legacyJsMessage(context, error.message)
                  : context.t('Could not open this chapter.'),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: retry,
              icon: const Icon(Icons.refresh),
              label: Text(context.t('Retry')),
            ),
          ],
        ),
      ),
    );

class _Search extends ConsumerStatefulWidget {
  const _Search(this.source, this.resume);
  final AddonReaderResume? resume;
  final _Source source;
  @override
  ConsumerState<_Search> createState() => _SearchState();
}

class _SearchState extends ConsumerState<_Search> {
  bool expanded = false;
  LegacyJsSearchResult? selected;
  int tab = 0;
  late final query = TextEditingController(
    text: widget.resume?.title ?? widget.source.item?.title,
  );
  late Future<List<LegacyJsSearchResult>>? results = query.text.isEmpty
      ? null
      : search();

  @override
  void initState() {
    super.initState();
    final resume = widget.resume;
    if (resume != null) {
      final request = results;
      request?.then((entries) {
        if (!mounted || request != results) return;
        final policy = AddonContentPolicy.fromPolicy(
          ref.read(metadataContentPolicyProvider),
        );
        final matches = entries
            .where(
              (e) =>
                  validReaderMatch(e, policy) && readerId(e.href) == resume.id,
            )
            .toList();
        if (matches.length == 1) {
          setState(() {
            selected = matches.single;
            tab = 1;
          });
        }
      }).ignore();
    }
  }

  Future<List<LegacyJsSearchResult>> search() {
    final addon = widget.source.addon;
    final keyword = query.text.trim();
    return ref
        .read(legacyJsRuntimeProvider)
        .searchResults(
          addon: addon,
          keyword: keyword,
          languageCode: addon.manifest.language,
          titleVariants: [
            LegacyJsTitleVariant(
              languageCode: addon.manifest.language,
              title: keyword,
            ),
          ],
          shouldCancel: () => !mounted,
        );
  }

  void submit() {
    FocusScope.of(context).unfocus();
    if (query.text.trim().isEmpty) return;
    final next = search();
    setState(() {
      results = next;
      expanded = false;
    });
  }

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final policy = AddonContentPolicy.fromPolicy(
      ref.watch(metadataContentPolicyProvider),
    );
    final match = selected;
    final available = match != null && validReaderMatch(match, policy);
    final chapters = available && tab == 1;
    final addon = source.addon;
    return Scaffold(
      appBar: AppBar(title: Text(addon.manifest.sourceName)),
      body: AdaptivePage(
        maxWidth: 930,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SourceSelectionTabs(
              selectedTab: chapters ? 1 : 0,
              hasEpisodes: available,
              reading: true,
              onTabSelected: (i) => setState(() => tab = i),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (!chapters && results == null)
              TextField(
                controller: query,
                autofocus: true,
                maxLength: 160,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => submit(),
                decoration: InputDecoration(
                  hintText: context.t('Search'),
                  counterText: '',
                  suffixIcon: IconButton(
                    onPressed: submit,
                    tooltip: context.t('Search'),
                    icon: const Icon(Icons.search_rounded),
                  ),
                ),
              ),
            Expanded(
              child: chapters
                  ? LegacyJsChapterPicker(
                      addon: addon,
                      item:
                          source.item ??
                          (widget.resume?.id == readerId(match.href) &&
                                  widget.resume?.addon == addon.id
                              ? widget.resume?.library
                              : null),
                      match: match,
                      onFindSources: () => setState(() => tab = 0),
                    )
                  : FutureBuilder<List<LegacyJsSearchResult>>(
                      future: results,
                      builder: (context, snapshot) {
                        if (results == null) return const SizedBox.shrink();
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        void customSearch(String text) {
                          query.text = text;
                          submit();
                        }

                        final items =
                            (snapshot.data ?? const <LegacyJsSearchResult>[])
                                .where((r) => validReaderMatch(r, policy))
                                .take(100)
                                .toList();
                        return SingleChildScrollView(
                          child: readerArtworkLayer(
                            items.isEmpty
                                ? AddonSearchHeader(
                                    name: addon.manifest.sourceName,
                                    iconUrl: addon.manifest.iconUrl,
                                    onSearch: customSearch,
                                    status: snapshot.hasError
                                        ? legacyJsMessage(
                                            context,
                                            snapshot.error
                                                    is LegacyJsAddonException
                                                ? (snapshot.error!
                                                          as LegacyJsAddonException)
                                                      .message
                                                : 'Could not load sources.',
                                          )
                                        : context.t('No results'),
                                    onRetry: snapshot.hasError ? submit : null,
                                  )
                                : LegacyJsResultGroup(
                                    reading: true,
                                    addonName: addon.manifest.sourceName,
                                    iconUrl: addon.manifest.iconUrl,
                                    results: items,
                                    selectedHref: match?.href,
                                    showMore: expanded,
                                    onToggleMore: () =>
                                        setState(() => expanded = !expanded),
                                    onCustomSearch: customSearch,
                                    onResultTapped: (result) => setState(() {
                                      selected = result;
                                      tab = 1;
                                    }),
                                  ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

class LegacyJsChapterPicker extends ConsumerStatefulWidget {
  const LegacyJsChapterPicker({
    super.key,
    required this.addon,
    required this.match,
    required this.onFindSources,
    this.item,
    this.resume,
  });
  final LegacyJsInstalledAddon addon;
  final MediaItem? item;

  /// Accepted by the user: its chapter opens once the list is loaded.
  final ResumeChoice? resume;
  final LegacyJsSearchResult match;
  final VoidCallback onFindSources;
  @override
  ConsumerState<LegacyJsChapterPicker> createState() => _ChaptersState();
}

typedef _Loaded = ({Object? chapters, SharedPreferences prefs});

class _ChaptersState extends ConsumerState<LegacyJsChapterPicker> {
  late Future<_Loaded> data = load();
  String? recent;
  String get book => readerId([
    LegacyJsNames.readerIdentity,
    widget.addon.id,
    widget.match.href,
  ]);
  late final key =
      '${LegacyJsNames.readerCheckpointPrefix}${_digest(jsonEncode([widget.addon.id, widget.match.href]))}';

  @override
  void initState() {
    super.initState();
    if (widget.resume case final choice?) {
      // A failed load shows its own Retry, and the list stays usable.
      continueWith(choice).ignore();
    }
  }

  Future<void> continueWith(ResumeChoice choice) async {
    final loaded = await data;
    if (!mounted) return;
    final chapters = legacyJsChapters(
      loaded.chapters,
      AddonContentPolicy.fromPolicy(ref.read(metadataContentPolicyProvider)),
    );
    var index = choice.entry.isEmpty
        ? [
            for (var i = 0; i < chapters.length; i++)
              legacyJsTrackerChapter(chapters, i),
          ].indexOf(choice.number.toInt())
        : chapters.indexWhere(
            (chapter) => resumeEntryKey(chapter.href) == choice.entry,
          );
    if (index < 0) return;
    if (choice.chapterFinished) {
      final next = adjacentLegacyJsChapter(chapters, index, 1);
      if (next == null) return;
      index = next;
    }
    await open(chapters, loaded.prefs, index);
  }

  Future<void> open(
    List<LegacyJsChapter> chapters,
    SharedPreferences prefs,
    int index,
  ) async {
    final store = ref.read(readerRepositoryProvider);
    final saved = prefs.getStringList(store?.checkpointKey(prefs, key) ?? key);
    final source = _Source(widget.addon, widget.item);
    final selected = chapters[index];
    final page = saved?.length == 2 && _digest(selected.href) == saved!.first
        ? int.tryParse(saved.last) ?? 0
        : 0;
    await source.open(
      context,
      ReaderHost(
        child: _Read(
          source,
          widget.match,
          chapters,
          index,
          page,
          key,
          prefs,
          widget.onFindSources,
        ),
      ),
      result: widget.match,
      chapter: selected.rating,
    );
    if (mounted && store != null) {
      await store.ready();
      recent = (await store.read(book, 'position'))?['slot'] as String?;
    }
    if (mounted) setState(() {});
  }

  Future<_Loaded> load() async {
    final store = ref.read(readerRepositoryProvider);
    if (store != null) {
      try {
        if (store.supported) {
          await store.prepare(book).timeout(const Duration(seconds: 2));
        }
        recent = (await store.read(book, 'position'))?['slot'] as String?;
      } on Object {
        /* Legacy fallback. */
      }
    }
    if (!mounted) throw const LegacyJsAddonException('Reading stopped.');
    final value = await ref
        .read(legacyJsRuntimeProvider)
        .readResource(widget.addon, widget.match.href, pages: false);
    return (chapters: value, prefs: await SharedPreferences.getInstance());
  }

  void retry() {
    final next = load();
    setState(() {
      data = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    final policy = AddonContentPolicy.fromPolicy(
      ref.watch(metadataContentPolicyProvider),
    );
    final store = ref.watch(readerRepositoryProvider);
    return FutureBuilder<_Loaded>(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) return _error(context, snapshot.error, retry);
        final value = snapshot.requireData;
        final List<LegacyJsChapter> chapters;
        try {
          chapters = legacyJsChapters(value.chapters, policy);
        } on LegacyJsAddonException catch (e) {
          return _error(context, e, retry);
        }
        final available = {
          for (final c in chapters)
            (c.volume, c.number, c.number == null ? c.href : null),
        }.length;
        final saved = value.prefs.getStringList(
          store?.checkpointKey(value.prefs, key) ?? key,
        );
        final exact = recent == null
            ? -1
            : chapters.indexWhere((c) => readerId(c.href) == recent);
        final last = exact >= 0
            ? exact
            : saved?.length == 2
            ? chapters.indexWhere((c) => _digest(c.href) == saved!.first)
            : -1;
        return ListView.separated(
          padding: EdgeInsets.zero,
          itemCount: 1 + chapters.length + (last >= 0 ? 1 : 0),
          separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
          itemBuilder: (context, row) {
            if (row == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  readerArtworkLayer(
                    AddonSearchHeader(
                      name: [
                        widget.addon.manifest.sourceName,
                        if (available > 0)
                          context.tf('Chapters in this edition · {count}', {
                            'count': available,
                          }),
                      ].join('  •  '),
                      iconUrl: widget.addon.manifest.iconUrl,
                      status: widget.match.title,
                    ),
                  ),
                  if (chapters.isEmpty) ...[
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      context.t(
                        'This edition has no available chapters. Try another result or source.',
                      ),
                    ),
                    Wrap(
                      spacing: AppSpacing.sm,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: widget.onFindSources,
                          icon: const Icon(Icons.search_rounded),
                          label: Text(context.t('Find Sources')),
                        ),
                        TextButton.icon(
                          onPressed: retry,
                          icon: const Icon(Icons.refresh),
                          label: Text(context.t('Retry')),
                        ),
                      ],
                    ),
                  ],
                ],
              );
            }
            final resume = row == 1 && last >= 0;
            final index = resume ? last : row - (last >= 0 ? 2 : 1);
            final chapter = chapters[index];
            final tile = SourceChapterTile(
              label: chapter.label,
              number: chapter.number ?? (index + 1).toString(),
              resume: resume,
              onTap: () => open(chapters, value.prefs, index),
            );
            if (resume || index == 0) return tile;
            final gap = legacyJsChapterGap(chapters[index - 1], chapter);
            if (gap == null) return tile;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(child: Text(_gapMessage(context, gap))),
                      IconButton(
                        tooltip: context.t('Find Sources'),
                        icon: const Icon(Icons.manage_search_rounded),
                        onPressed: widget.onFindSources,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                tile,
              ],
            );
          },
        );
      },
    );
  }
}

String _gapMessage(BuildContext context, ({int first, int last}) gap) =>
    gap.first == gap.last
    ? context.tf('Chapter {n} is unavailable in this edition.', {
        'n': gap.first,
      })
    : context.tf('Chapters {first}–{last} are unavailable in this edition.', {
        'first': gap.first,
        'last': gap.last,
      });

class _Read extends ConsumerStatefulWidget {
  const _Read(
    this.source,
    this.match,
    this.chapters,
    this.start,
    this.page,
    this.prefKey,
    this.prefs,
    this.findSources,
  );
  final _Source source;
  final LegacyJsSearchResult match;
  final List<LegacyJsChapter> chapters;
  final int start, page;
  final String prefKey;
  final SharedPreferences prefs;
  final VoidCallback findSources;
  @override
  ConsumerState<_Read> createState() => _ReadState();
}

class _ReadState extends ConsumerState<_Read> {
  late int index = widget.start;
  late int initialPage = widget.page;
  late Future<Object?> raw = load();
  int? ahead;
  bool remembered = false;
  Future<Object?>? future;
  void preload(int next) {
    if (next >= widget.chapters.length || ahead == next) return;
    final policy = AddonContentPolicy.fromPolicy(
      ref.read(metadataContentPolicyProvider),
    );
    if (!policy.allowsTransport([widget.chapters[next].rating])) return;
    ahead = next;
    future = ref
        .read(legacyJsRuntimeProvider)
        .readResource(
          widget.source.addon,
          widget.chapters[next].href,
          pages: true,
        );
    future!.ignore();
  }

  int? neighbor(int direction) =>
      adjacentLegacyJsChapter(widget.chapters, index, direction);

  AddonCancellation cancel = AddonCancellation();
  Future<Object?> load() => ref
      .read(legacyJsRuntimeProvider)
      .readResource(
        widget.source.addon,
        widget.chapters[index].href,
        pages: true,
      );

  void go(int next) {
    if (!mounted) return;
    final policy = AddonContentPolicy.fromPolicy(
      ref.read(metadataContentPolicyProvider),
    );
    if (!policy.allowsTransport([widget.chapters[next].rating])) return;
    setState(() {
      cancel.cancel();
      cancel = AddonCancellation();
      if (index != next) initialPage = 0;
      index = next;
      raw = ahead == next ? future! : load();
      ahead = null;
      future = null;
    });
  }

  @override
  void dispose() {
    cancel.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final policy = AddonContentPolicy.fromPolicy(
      ref.watch(metadataContentPolicyProvider),
    );
    final repository = ref.watch(readerRepositoryProvider);
    final chapter = widget.chapters[index];
    final tracking = readerTracking(
      ref,
      widget.source.item,
      legacyJsTrackerChapter(widget.chapters, index),
    );
    final addon = widget.source.addon;
    if (!policy.allowsTransport([chapter.rating])) return _stopped(context);
    return FutureBuilder<Object?>(
      key: ObjectKey(raw),
      future: raw,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(),
            body: _error(context, snapshot.error, () => go(index)),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: CircularProgressIndicator()),
          );
        }
        final LegacyJsReading data;
        try {
          data = legacyJsReading(snapshot.data, addon.manifest, policy);
        } on Object catch (e) {
          return Scaffold(
            appBar: AppBar(),
            body: _error(context, e, () => go(index)),
          );
        }
        final text = data.paragraphs.isNotEmpty;
        final pages = data.paragraphs;
        final sections = legacySections(pages);
        final previous = neighbor(-1), next = neighbor(1);
        final resume = text
            ? sections.indexOf(initialPage).clamp(0, sections.length - 1)
            : initialPage;
        final token = cancel;
        final item = widget.source.item;
        // The reader reports once more while it closes.
        final choices = ref.read(resumeChoicesProvider);
        return AddonPageReader(
          key: ValueKey((token, repository)),
          onFinish: tracking?.finish,
          autoFinish: tracking?.enabled ?? false,
          progressControl: tracking == null
              ? null
              : const ReaderAutoProgressSwitch(),
          repository: repository,
          document: ReaderDocument(
            blocks: data.blocks,
            sizes: data.sizes,
            illustration: (url) => legacyJsReaderImage(url, token),
          ),
          source: ReaderSourceAdapter(
            identity: [
              LegacyJsNames.readerIdentity,
              addon.id,
              widget.match.href,
            ],
            title: widget.match.title,
            chapters: [
              for (final (i, c) in widget.chapters.indexed)
                ReaderChapter(
                  c.href,
                  c.label,
                  group: c.volume,
                  translation: c.translation,
                  gapBefore: i == 0
                      ? null
                      : switch (legacyJsChapterGap(widget.chapters[i - 1], c)) {
                          final gap? => _gapMessage(context, gap),
                          null => null,
                        },
                ),
            ],
            index: index,
            select: go,
            preload: next == null ? null : () => preload(next),
            sources: () {
              Navigator.pop(context);
              widget.findSources();
            },
          ),
          prefetch: !text,
          load: text
              ? null
              : (i, cancellation) =>
                    legacyJsReaderImage(data.images[i], cancellation),
          title: chapter.label,
          rtl:
              !text &&
              (widget.match.raw['readingDirection'] ??
                      addon.manifest.raw['readingDirection']) ==
                  'rtl',
          initialPage: resume,
          asText: text,
          count: text ? pages.length : data.images.length,
          read: (page) async => text
              ? Uint8List.fromList(utf8.encode(pages[page]))
              : legacyJsReaderImage(data.images[page], token),
          onPosition: item == null
              ? null
              : (page, progress) => choices
                    .save(
                      item.type,
                      item.id,
                      ResumeChoice(
                        addon: addon.id,
                        addonName: addon.manifest.sourceName,
                        match: widget.match,
                        number:
                            legacyJsTrackerChapter(
                              widget.chapters,
                              index,
                            )?.toDouble() ??
                            0,
                        entry: resumeEntryKey(chapter.href),
                        label: chapter.label,
                        page: page,
                        pages: text ? pages.length : data.images.length,
                        read: progress,
                        text: text,
                        next: next == null ? '' : widget.chapters[next].label,
                      ),
                    )
                    .ignore(),
          onPage: (page) async {
            if (token.isCancelled) return;
            final legacy = [
              _digest(chapter.href),
              (text ? sections[page] : page).toString(),
            ];
            if (repository == null) {
              await widget.prefs.setStringList(widget.prefKey, legacy);
              return;
            }
            await repository.saveCheckpoint(
              widget.prefs,
              widget.prefKey,
              legacy,
            );
            if (remembered || !mounted || token.isCancelled) return;
            remembered = true;
            await rememberAddonReading((
              addon: addon.id,
              type: LegacyJsNames.readerType,
              id: readerId(widget.match.href),
              title: widget.match.title,
              rating: readerRating(widget.match.raw).name,
              library: widget.source.item,
            ), repository: repository);
            if (mounted) ref.invalidate(lastAddonReadingProvider);
          },
          previousChapter: previous == null ? null : () => go(previous),
          nextChapter: next == null ? null : () => go(next),
        );
      },
    );
  }
}
