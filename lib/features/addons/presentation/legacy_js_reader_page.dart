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
import '../../reader/reader_discord.dart';
import '../../reader/reader_document.dart';
import '../../reader/reader_repository.dart';
import '../../reader/reader_route.dart';
import '../../reader/reader_tracking.dart';
import '../../reader/reader_translation_picker.dart';
import '../../settings/application/content_safety_preferences.dart';
import '../../watch/application/resume_choice.dart';
import '../application/addon_capabilities.dart';
import '../application/legacy_addon_access.dart';
import '../application/legacy_js_addons_provider.dart';
import '../application/legacy_reader_policy.dart';
import '../data/addon_transport.dart';
import '../data/legacy_js_reader_image.dart';
import '../domain/chapter_progress.dart';
import '../domain/legacy_js_models.dart';
import '../domain/legacy_js_reader.dart';
import '../protocol/addon_protocol.dart';
import 'addon_page_reader.dart';
import 'chapter_picker_list.dart';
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
    readerAllows(legacyReaderPolicy(addon, content), addon.manifest.raw);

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
    bool reading = false,
  }) {
    Widget build(BuildContext context) => Consumer(
      builder: (context, ref, _) {
        final content = ref.watch(metadataContentPolicyProvider);
        final policy = legacyReaderPolicy(addon, content);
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
    );
    return Navigator.of(context, rootNavigator: true).push<void>(
      reading
          ? ReaderPageRoute<void>(builder: build)
          : MaterialPageRoute<void>(builder: build),
    );
  }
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
}) {
  final source = _Source(addon, item);
  return source.open(context, _Search(source));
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
  const _Search(this.source);
  final _Source source;
  @override
  ConsumerState<_Search> createState() => _SearchState();
}

class _SearchState extends ConsumerState<_Search> {
  bool expanded = false;
  LegacyJsSearchResult? selected;
  int tab = 0;
  late final query = TextEditingController(text: widget.source.item?.title);
  late Future<List<LegacyJsSearchResult>>? results = query.text.isEmpty
      ? null
      : search();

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
    final policy = legacyReaderPolicy(
      source.addon,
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
                      item: source.item,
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
                                    hideCovers: hideWebReaderCovers(addon),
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

/// Filtering must not turn volume-local numbers into tracker progress.
class _Edition {
  _Edition(this.all, this.variants, this.choice) {
    indices = variants.indices(choice);
    visible = {for (final (i, source) in indices.indexed) source: i};
    final tracker = legacyJsTrackerNumbers(all);
    chapters = [for (final i in indices) all[i]];
    numbers = [for (final i in indices) tracker[i]];
  }

  final List<LegacyJsChapter> all;
  final ReaderTranslations variants;
  final ReaderTranslation? choice;
  late final List<int> indices;
  late final Map<int, int> visible;
  late final List<LegacyJsChapter> chapters;
  late final List<int?> numbers;
  int get count => variants.options[choice ?? (language: '*', team: '*')] ?? 0;

  // A language filter must not create a shortcut past an extra or a gap.
  int? neighbor(int index, int step) {
    final next = adjacentLegacyJsChapter(all, indices[index], step);
    return next == null ? null : visible[next];
  }

  _Edition select(ReaderTranslation value) => _Edition(all, variants, value);
}

String _choiceId(ReaderTranslation choice) =>
    readerId([choice.language, choice.team]);

String _translationLabel(BuildContext context, LegacyJsChapter chapter) {
  final variant = chapter.translation;
  if (variant.language.isEmpty && variant.team.isEmpty) return '';
  return readerTranslationLabel(context, variant);
}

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
  Set<String> done = const {};
  ReaderRepository? owner;
  bool prompted = false;

  String _translationKey(ReaderRepository? store) =>
      store?.scoped('$key.translation') ?? '$key.translation';

  _Edition edition(
    Object? raw,
    AddonContentPolicy policy,
    SharedPreferences prefs,
    ReaderRepository? store,
  ) {
    final all = legacyJsChapters(raw, policy);
    final variants = ReaderTranslations([
      for (final c in all)
        ((c.volume, c.number, c.number == null ? c.href : null), c.translation),
    ]);
    final saved = prefs.getString(_translationKey(store));
    final choice = saved == null || !variants.multiple
        ? null
        : variants.options.keys.where((v) => _choiceId(v) == saved).firstOrNull;
    return _Edition(all, variants, choice);
  }

  void saveChoice(
    SharedPreferences prefs,
    ReaderRepository? store,
    ReaderTranslation choice,
  ) {
    if (!mounted || !identical(store, ref.read(readerRepositoryProvider))) {
      return;
    }
    prefs.setString(_translationKey(store), _choiceId(choice)).ignore();
    setState(() {});
  }

  Future<void> choose(
    _Edition view,
    SharedPreferences prefs,
    ReaderRepository? store,
  ) async {
    final choice = await chooseReaderTranslation(
      context,
      options: view.variants.options,
      current: view.choice,
    );
    if (choice != null) saveChoice(prefs, store, choice);
  }

  Future<void> readPosition(ReaderRepository store) async {
    await store.ready();
    final position = await store.read(book, 'position');
    final completed = await store.completedChapters(book);
    if (!mounted || !identical(store, ref.read(readerRepositoryProvider))) {
      return;
    }
    owner = store;
    recent = position?['slot'] as String?;
    done = completed;
  }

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
    final store = ref.read(readerRepositoryProvider);
    var view = edition(
      loaded.chapters,
      legacyReaderPolicy(widget.addon, ref.read(metadataContentPolicyProvider)),
      loaded.prefs,
      store,
    );
    // An explicitly accepted entry can be from a different translation
    // than the last filter (for example, after choosing a filter and leaving).
    if (choice.entry.isNotEmpty && view.choice != null) {
      final match = view.all
          .where((c) => choice.isEntry(resumeEntryKey(c.href)))
          .singleOrNull;
      if (match == null) return;
      if (!view.chapters.contains(match)) {
        view = view.select(match.translation);
        saveChoice(loaded.prefs, store, match.translation);
      }
    }
    final chapters = view.chapters;
    var index = choice.entry.isEmpty
        ? view.numbers.indexed
                  .where((e) => e.$2 == choice.number)
                  .singleOrNull
                  ?.$1 ??
              -1
        : chapters.indexWhere(
            (chapter) => choice.isEntry(resumeEntryKey(chapter.href)),
          );
    if (index < 0) return;
    if (choice.chapterFinished) {
      final next = view.neighbor(index, 1);
      if (next == null) return;
      index = next;
    }
    await open(view, loaded.prefs, index);
  }

  Future<void> open(_Edition view, SharedPreferences prefs, int index) async {
    final store = ref.read(readerRepositoryProvider);
    final saved = prefs.getStringList(store?.checkpointKey(prefs, key) ?? key);
    final source = _Source(widget.addon, widget.item);
    final selected = view.chapters[index];
    final page = saved?.length == 2 && _digest(selected.href) == saved!.first
        ? int.tryParse(saved.last) ?? 0
        : 0;
    await source.open(
      context,
      ReaderHost(
        child: _Read(
          source,
          widget.match,
          view,
          (v) => saveChoice(prefs, store, v),
          index,
          page,
          key,
          prefs,
          widget.onFindSources,
        ),
      ),
      result: widget.match,
      chapter: selected.rating,
      reading: true,
    );
    if (mounted && store != null) {
      try {
        await readPosition(store);
      } on Object {
        // Keep the source checkpoint usable when local storage is unavailable.
      }
    }
    if (mounted) setState(() {});
  }

  Future<_Loaded> load() async {
    final store = ref.read(readerRepositoryProvider);
    if (store != null) {
      try {
        await store.prepareForReading(book);
        await readPosition(store);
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
    final policy = legacyReaderPolicy(
      widget.addon,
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
        final _Edition view;
        try {
          view = edition(value.chapters, policy, value.prefs, store);
        } on LegacyJsAddonException catch (e) {
          return _error(context, e, retry);
        }
        final chapters = view.chapters;
        final available = view.count;
        void pickTranslation() => choose(view, value.prefs, store);
        if (!prompted &&
            view.variants.multiple &&
            widget.resume == null &&
            view.choice == null) {
          prompted = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && ModalRoute.of(context)?.isCurrent == true) {
              pickTranslation();
            }
          });
        }
        final saved = value.prefs.getStringList(
          store?.checkpointKey(value.prefs, key) ?? key,
        );
        final exact = recent == null || !identical(owner, store)
            ? -1
            : chapters.indexWhere((c) => readerId(c.href) == recent);
        final last = exact >= 0
            ? exact
            : saved?.length == 2
            ? chapters.indexWhere((c) => _digest(c.href) == saved!.first)
            : -1;
        final numbers = view.numbers;
        void select(int index) => open(view, value.prefs, index);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (view.variants.multiple)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ReaderTranslationButton(
                    current: view.choice,
                    onPressed: pickTranslation,
                  ),
                ),
              ),
            Expanded(
              child: ChapterPickerList(
                key: ValueKey(view.choice),
                item: widget.item,
                chapters: [
                  for (final (index, chapter) in chapters.indexed)
                    (
                      number: numbers[index],
                      volume: positiveChapterNumber(chapter.volume),
                      done:
                          identical(owner, store) &&
                          done.isNotEmpty &&
                          done.contains(readerId(chapter.href)),
                    ),
                ],
                number: (i) => chapters[i].number,
                checkpoint: last < 0 ? null : last,
                next: (i) => view.neighbor(i, 1),
                open: select,
                header: Column(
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
                ),
                builder: (context, index, read, resume) {
                  final chapter = chapters[index];
                  final tile = SourceChapterTile(
                    label:
                        view.variants.multiple &&
                            (view.choice == null || view.choice!.team == '*')
                        ? [
                            chapter.label,
                            _translationLabel(context, chapter),
                          ].where((part) => part.isNotEmpty).join(' — ')
                        : chapter.label,
                    number: chapter.number ?? (index + 1).toString(),
                    read: read,
                    resume: resume,
                    onTap: () => select(index),
                  );
                  if (index == 0) return tile;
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
              ),
            ),
          ],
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
    this.edition,
    this.saveChoice,
    this.start,
    this.page,
    this.prefKey,
    this.prefs,
    this.findSources,
  );
  final _Source source;
  final LegacyJsSearchResult match;
  final _Edition edition;
  final ValueChanged<ReaderTranslation> saveChoice;
  final int start, page;
  final String prefKey;
  final SharedPreferences prefs;
  final VoidCallback findSources;
  @override
  ConsumerState<_Read> createState() => _ReadState();
}

class _ReadState extends ConsumerState<_Read> {
  late _Edition edition = widget.edition;
  List<LegacyJsChapter> get chapters => edition.chapters;
  late int index = widget.start;
  late int initialPage = widget.page;
  ReaderChapterEntry entry = ReaderChapterEntry.resume;
  late Future<Object?> raw = load();
  int? ahead;
  Future<Object?>? future;
  void preload(int next) {
    if (next >= chapters.length || ahead == next) return;
    final policy = legacyReaderPolicy(
      widget.source.addon,
      ref.read(metadataContentPolicyProvider),
    );
    if (!policy.allowsTransport([chapters[next].rating])) return;
    ahead = next;
    future = ref
        .read(legacyJsRuntimeProvider)
        .readResource(widget.source.addon, chapters[next].href, pages: true);
    future!.ignore();
  }

  int? neighbor(int direction) => edition.neighbor(index, direction);

  AddonCancellation cancel = AddonCancellation();
  Future<Object?> load() => ref
      .read(legacyJsRuntimeProvider)
      .readResource(widget.source.addon, chapters[index].href, pages: true);

  void selectTranslation(ReaderTranslation choice) {
    if (!mounted) return;
    final policy = legacyReaderPolicy(
      widget.source.addon,
      ref.read(metadataContentPolicyProvider),
    );
    final chapter = chapters[index];
    final updated = edition.select(choice);
    // A picker may still be open when the user's content settings change.
    if (updated.chapters.isEmpty ||
        updated.chapters.any((c) => !policy.allowsTransport([c.rating]))) {
      Navigator.pop(context);
      return;
    }
    widget.saveChoice(choice);
    final target = updated.chapters.indexWhere((c) => c.href == chapter.href);
    if (target >= 0) {
      setState(() {
        edition = updated;
        index = target;
        ahead = null;
        future = null;
      });
      return;
    }
    // The same number can have several releases. In that case let the user
    // choose a row instead of silently opening the first one.
    final matching = updated.chapters.indexed.where(
      (e) =>
          chapter.number != null &&
          e.$2.number == chapter.number &&
          e.$2.volume == chapter.volume,
    );
    final exact = matching.singleOrNull;
    if (exact == null) {
      Navigator.pop(context);
      return;
    }
    go(exact.$1, switched: updated);
  }

  void go(
    int next, {
    _Edition? switched,
    ReaderChapterEntry at = ReaderChapterEntry.resume,
  }) {
    if (!mounted) return;
    final policy = legacyReaderPolicy(
      widget.source.addon,
      ref.read(metadataContentPolicyProvider),
    );
    final target = switched ?? edition;
    if (!policy.allowsTransport([target.chapters[next].rating])) return;
    setState(() {
      if (switched != null) {
        edition = switched;
        ahead = null;
        future = null;
        initialPage = 0;
      }
      cancel.cancel();
      cancel = AddonCancellation();
      if (index != next || switched != null) {
        initialPage = 0;
        entry = at;
      }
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
    final policy = legacyReaderPolicy(
      widget.source.addon,
      ref.watch(metadataContentPolicyProvider),
    );
    final repository = ref.watch(readerRepositoryProvider);
    final chapter = chapters[index];
    final trackerNumber = edition.numbers[index];
    final tracking = readerTracking(ref, widget.source.item, trackerNumber);
    final addon = widget.source.addon;
    if (!policy.allowsTransport([chapter.rating])) return _stopped(context);
    final discord = readerDiscord(
      ref,
      media: widget.source.item,
      sourceTitle: widget.match.title,
      chapter: num.tryParse(chapter.number ?? ''),
      ratings: [
        readerRating(addon.manifest.raw),
        readerRating(widget.match.raw),
        AddonContentPolicy.rating(widget.match.raw['artworkClassification']),
        chapter.rating,
      ],
    );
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
        final nextLabel = next == null ? '' : chapters[next].label;
        final resume = text
            ? sections.indexOf(initialPage).clamp(0, sections.length - 1)
            : initialPage;
        final token = cancel;
        final item = widget.source.item;
        // The reader reports once more while it closes.
        final choices = ref.read(resumeChoicesProvider);
        return AddonPageReader(
          key: ValueKey((token, repository)),
          discord: text ? null : discord?.withPageRatings(data.ratings),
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
            entry: entry,
            identity: [
              LegacyJsNames.readerIdentity,
              addon.id,
              widget.match.href,
            ],
            title: widget.match.title,
            chapters: [
              for (final (i, c) in chapters.indexed)
                ReaderChapter(
                  c.href,
                  c.label,
                  group: c.volume,
                  translation: _translationLabel(context, c),
                  gapBefore: i == 0
                      ? null
                      : switch (legacyJsChapterGap(chapters[i - 1], c)) {
                          final gap? => _gapMessage(context, gap),
                          null => null,
                        },
                ),
            ],
            index: index,
            select: go,
            translations: !edition.variants.multiple
                ? null
                : (
                    options: edition.variants.options,
                    current: edition.choice,
                    select: selectTranslation,
                  ),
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
                        number: trackerNumber?.toDouble() ?? 0,
                        entry: resumeEntryKey(chapter.href),
                        label: chapter.label,
                        page: page,
                        pages: text ? pages.length : data.images.length,
                        read: progress,
                        text: text,
                        next: nextLabel,
                      ),
                      ids: item.externalIds,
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
          },
          previousChapter: previous == null
              ? null
              : ({entry = ReaderChapterEntry.resume}) =>
                    go(previous, at: entry),
          nextChapter: next == null
              ? null
              : ({entry = ReaderChapterEntry.resume}) => go(next, at: entry),
        );
      },
    );
  }
}
