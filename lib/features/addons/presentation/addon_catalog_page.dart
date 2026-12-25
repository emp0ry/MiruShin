import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/media_item.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/portable_journal.dart';
import '../../player/application/player_host.dart';
import '../../player/domain/player_models.dart';
import '../../player/presentation/player_host_layer.dart';
import '../../reader/reader_document.dart';
import '../../reader/reader_repository.dart';
import '../../reader/reader_tracking.dart';
import '../../watch/application/resume_choice.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_chapter.dart';
import '../application/addon_playback.dart';
import '../application/addon_shortcut.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_download_target.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/media_identity.dart';
import '../protocol/torrent_source.dart';
import 'addon_page_reader.dart';
import 'source_selection_widgets.dart';
import 'stream_ready_sheet.dart';
import 'torrent_playback_consent.dart';

class AddonCatalogPage extends ConsumerStatefulWidget {
  const AddonCatalogPage({
    super.key,
    required this.addon,
    this.readingOnly = false,
    this.libraryManga,
    this.searchFor,
  });

  final NetworkAddon addon;
  final bool readingOnly;
  final MediaItem? libraryManga;
  final MediaItem? searchFor;

  @override
  ConsumerState<AddonCatalogPage> createState() => _AddonCatalogPageState();
}

class _AddonCatalogPageState extends ConsumerState<AddonCatalogPage> {
  final GlobalKey<FormState> _form = GlobalKey<FormState>();
  final Map<String, String> _filters = {};
  final List<AddonMedia> _results = [];
  AddonCancellation _cancellation = AddonCancellation();
  late final catalogs = [
    if (!widget.readingOnly)
      for (final AddonCatalog catalog in widget.addon.manifest.catalogs)
        (catalog: catalog, extended: false),
    for (final AddonCatalog catalog
        in widget.addon.capabilities?.catalogs ?? const <AddonCatalog>[])
      if (!widget.readingOnly || widget.addon.canRead(catalog.type))
        (catalog: catalog, extended: true),
  ];
  late int _catalog = () {
    final index = _subject == null
        ? -1
        : catalogs.indexWhere((c) => c.catalog.extras.containsKey('search'));
    return index < 0 ? 0 : index;
  }();
  MediaItem? get _subject => widget.searchFor ?? widget.libraryManga;
  late final _query = TextEditingController(text: _subject?.title ?? '');
  late final _link = _subject == null
      ? null
      : AddonShortcut(_subject!.id, widget.addon.key, widget.addon.url);
  late Future<List<String>?>? _saved = _link?.read();

  Future<void> _openResult(AddonMedia item, bool extended) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AddonTitlePage(
          addon: widget.addon,
          preview: item,
          extended: extended,
          libraryManga: widget.libraryManga,
        ),
      ),
    );
  }

  Widget _shortcut() => FutureBuilder<List<String>?>(
    future: _saved,
    builder: (context, snap) {
      final row = snap.data;
      if (row == null ||
          (!catalogs.any(
                (entry) =>
                    entry.catalog.type == row[0] &&
                    entry.extended == (row[2] == 'x'),
              ) &&
              !_directTypes.contains(row[0]))) {
        return const SizedBox.shrink();
      }
      return ListTile(
        leading: const Icon(Icons.bookmark_outline),
        title: Text(context.t('Open saved match')),
        subtitle: Text(row[1], maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: IconButton(
          tooltip: context.t('Forget match'),
          icon: const Icon(Icons.link_off),
          onPressed: () async {
            await _link?.remove();
            if (mounted) {
              setState(() {
                _saved = _link?.read();
              });
            }
          },
        ),
        onTap: () => _openResult(
          AddonMedia(
            {'id': row[1], 'type': row[0], 'name': row[1]},
            expectedType: row[0],
            extended: row[2] == 'x',
          ),
          row[2] == 'x',
        ),
      );
    },
  );

  Widget _saveButton(AddonMedia item, bool extended) => IconButton(
    tooltip: context.t('Remember match on this device'),
    icon: const Icon(Icons.bookmark_add_outlined),
    onPressed: () async {
      await _link?.save(item.type, item.id, extended);
      if (mounted) {
        setState(() {
          _saved = _link?.read();
        });
      }
    },
  );

  Set<String> get _directTypes => {
    if (widget.readingOnly)
      ...widget.addon.readingTypes
    else
      ...{
        ...widget.addon.manifest.typesFor('meta'),
        ...widget.addon.manifest.typesFor('stream'),
      }.where(isAddonVideoType),
  };
  bool _busy = false;
  bool _hasSearched = false;
  bool _hasMore = false;
  int _offset = 0;
  String? _error;

  @override
  void dispose() {
    _cancellation.cancel();
    _query.dispose();
    super.dispose();
  }

  void _changeCatalog(int index) {
    _cancellation.cancel();
    setState(() {
      _catalog = index;
      _filters.clear();
      _results.clear();
      _offset = 0;
      _error = null;
      _hasSearched = false;
      _hasMore = false;
      _busy = false;
    });
  }

  Future<void> _search({bool more = false}) async {
    if (!_form.currentState!.validate()) return;
    final previous = Map.of(_filters);
    _form.currentState!.save();
    if (!mapEquals(previous, _filters)) more = false;
    _cancellation.cancel();
    final AddonCancellation cancellation = _cancellation = AddonCancellation();
    final AddonProtocol protocol = ref.read(addonProtocolProvider);
    final content = ref.read(metadataContentPolicyProvider);
    final canonical = widget.libraryManga;
    if (canonical != null && !content.allowsInstalledAddonSources(canonical)) {
      return;
    }
    final policy = AddonContentPolicy.fromPolicy(content);
    final (catalog: catalog, extended: extended) = catalogs[_catalog];
    final int offset = more ? _offset : 0;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final List<AddonMedia> results =
          await AddonLibrary(
            protocol,
            widget.addon,
            cancellation,
            policy: policy,
          ).catalog(
            catalog,
            extended: extended,
            matchesLibraryTitle: canonical == null
                ? null
                : (media) => _matchesLibraryReadingTitle(
                    canonical,
                    media,
                    widget.addon,
                  ),
            extras: {
              for (final MapEntry<String, String> filter in _filters.entries)
                if (filter.value.isNotEmpty) filter.key: filter.value,
              if (more) 'skip': '$offset',
            },
          );
      if (!mounted || cancellation.isCancelled) return;
      setState(() {
        if (!more) _results.clear();
        final Set<String> known = _results.map((item) => item.id).toSet();
        final int previous = _results.length;
        _results.addAll(results.where((item) => known.add(item.id)));
        _offset = offset + results.length;
        _hasMore =
            catalog.extras.containsKey('skip') && _results.length > previous;
        _hasSearched = true;
      });
    } on AddonException catch (error) {
      if (mounted && !cancellation.isCancelled) {
        setState(() => _error = error.message);
      }
    } on Object {
      if (mounted && !cancellation.isCancelled) {
        setState(() => _error = 'Could not load this catalog. Try again.');
      }
    } finally {
      if (mounted && !cancellation.isCancelled) setState(() => _busy = false);
    }
  }

  Future<void> _findById() async {
    final (String type, String id)? selected =
        await showDialog<(String, String)>(
          context: context,
          builder: (_) => _AddonIdDialog(types: _directTypes.toList()),
        );
    if (selected == null || !mounted) return;
    final (String type, String id) = selected;
    final AddonMedia preview = AddonMedia(
      {'id': id, 'type': type, 'name': id},
      expectedType: type,
      extended: widget.readingOnly,
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AddonTitlePage(
          addon: widget.addon,
          preview: preview,
          extended: widget.readingOnly,
          libraryManga: widget.libraryManga,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canonical = widget.libraryManga;
    if (canonical != null &&
        !ref
            .watch(metadataContentPolicyProvider)
            .allowsInstalledAddonSources(canonical)) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Text(context.t('Reading stopped due to content settings.')),
        ),
      );
    }
    if (widget.searchFor != null &&
        !ref
            .watch(metadataContentPolicyProvider)
            .allowsSelectedAddonSources(widget.searchFor!)) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Text(
            context.t(
              'This episode is restricted by your edition’s content policy.',
            ),
          ),
        ),
      );
    }
    if (catalogs.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.addon.manifest.name)),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: FilledButton(
              onPressed: _directTypes.isEmpty ? null : _findById,
              child: Text(context.t('Open by media ID')),
            ),
          ),
        ),
      );
    }
    final (catalog: catalog, extended: extended) = catalogs[_catalog];
    return Scaffold(
      appBar: AppBar(title: Text(widget.addon.manifest.name)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            if (_link != null) _shortcut(),
            if (_directTypes.isNotEmpty)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: _findById,
                  child: Text(context.t('Open by media ID')),
                ),
              ),
            DropdownButtonFormField<int>(
              initialValue: _catalog,
              decoration: InputDecoration(labelText: context.t('Catalog')),
              items: [
                for (final (int index, entry) in catalogs.indexed)
                  DropdownMenuItem(
                    value: index,
                    child: Text(entry.catalog.name),
                  ),
              ],
              onChanged: (int? index) {
                if (index != null) _changeCatalog(index);
              },
            ),
            const SizedBox(height: AppSpacing.md),
            if (_subject != null &&
                catalog.extras['search']?.options.isEmpty == true)
              Wrap(
                spacing: 8,
                children: [
                  for (final q
                      in <String>{
                            _subject!.title,
                            _subject!.originalTitle,
                            ..._subject!.aliases,
                          }
                          .where((q) => q.trim().isNotEmpty && q.length <= 256)
                          .take(6))
                    ActionChip(
                      label: Text(
                        q,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: _busy
                          ? null
                          : () {
                              _query.text = q;
                              _search();
                            },
                    ),
                ],
              ),
            Form(
              key: _form,
              child: Column(
                key: ValueKey(_catalog),
                children: [
                  for (final MapEntry<String, CatalogExtra> extra
                      in catalog.extras.entries)
                    if (extra.key != 'skip') ...[
                      if (extra.value.options.isNotEmpty)
                        DropdownButtonFormField<String>(
                          decoration: InputDecoration(labelText: extra.key),
                          items: [
                            for (final String option
                                in extra.value.options.toSet())
                              DropdownMenuItem(
                                value: option,
                                child: Text(option),
                              ),
                          ],
                          onChanged: _busy ? null : (_) {},
                          validator: (String? value) =>
                              extra.value.required && (value?.isEmpty ?? true)
                              ? context.t('Required')
                              : null,
                          onSaved: (String? value) =>
                              _filters[extra.key] = value ?? '',
                        )
                      else
                        TextFormField(
                          controller: extra.key == 'search' ? _query : null,
                          onFieldSubmitted: extra.key == 'search'
                              ? (_) => _search()
                              : null,
                          textInputAction: extra.key == 'search'
                              ? TextInputAction.search
                              : null,
                          decoration: InputDecoration(
                            labelText: extra.key == 'search'
                                ? context.t('Search')
                                : extra.key,
                          ),
                          maxLength: 256,
                          enabled: !_busy,
                          validator: (String? value) =>
                              extra.value.required &&
                                  (value?.trim().isEmpty ?? true)
                              ? context.t('Required')
                              : null,
                          onSaved: (String? value) =>
                              _filters[extra.key] = value?.trim() ?? '',
                        ),
                      const SizedBox(height: AppSpacing.sm),
                    ],
                ],
              ),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                onPressed: _busy ? null : _search,
                child: Text(
                  context.t(
                    catalog.extras.containsKey('search')
                        ? 'Search'
                        : 'Load catalog',
                  ),
                ),
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final String error)
              Text(context.l10n.message(error)),
            if (_hasSearched && _results.isEmpty)
              Text(context.t('No results.')),
            for (final AddonMedia item in _results.where(
              (item) => AddonContentPolicy.fromPolicy(
                ref.watch(metadataContentPolicyProvider),
              ).allows([item.rating]),
            ))
              ListTile(
                title: Text(item.title),
                subtitle: item.release.isEmpty ? null : Text(item.release),
                trailing: _link != null && AddonShortcut.valid(item.id)
                    ? _saveButton(item, extended)
                    : const Icon(Icons.chevron_right),
                onTap: () => _openResult(item, extended),
              ),
            if (_hasMore)
              TextButton(
                onPressed: _busy ? null : () => _search(more: true),
                child: Text(context.t('Load more')),
              ),
          ],
        ),
      ),
    );
  }
}

class _AddonIdDialog extends StatefulWidget {
  const _AddonIdDialog({required this.types});
  final List<String> types;

  @override
  State<_AddonIdDialog> createState() => _AddonIdDialogState();
}

class _AddonIdDialogState extends State<_AddonIdDialog> {
  final TextEditingController _id = TextEditingController();
  late String _type = widget.types.first;

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.t('Open by media ID')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DropdownButtonFormField<String>(
          initialValue: _type,
          items: [
            for (final String type in widget.types)
              DropdownMenuItem(value: type, child: Text(type)),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _type = value);
          },
          decoration: InputDecoration(labelText: context.t('Media type')),
        ),
        TextField(
          controller: _id,
          onChanged: (_) => setState(() {}),
          autocorrect: false,
          decoration: InputDecoration(labelText: context.t('Media ID')),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.t('Cancel')),
      ),
      FilledButton(
        onPressed: safeAddonRouteValue(_id.text.trim())
            ? () => Navigator.pop(context, (_type, _id.text.trim()))
            : null,
        child: Text(context.t('Open')),
      ),
    ],
  );
}

class AddonTitlePage extends ConsumerStatefulWidget {
  const AddonTitlePage({
    super.key,
    required this.addon,
    required this.preview,
    required this.extended,
    this.libraryManga,
    this.embedded = false,
    this.watchItem,
    this.resume,
  });
  final NetworkAddon addon;
  final AddonMedia preview;
  final bool extended;
  final MediaItem? libraryManga;
  final bool embedded;

  /// The library title this addon title was picked for.
  final MediaItem? watchItem;

  /// Accepted by the user: its episode or chapter opens once it is loaded.
  final ResumeOffer? resume;

  @override
  ConsumerState<AddonTitlePage> createState() => _AddonTitlePageState();
}

bool _matchesLibraryReadingTitle(
  MediaItem item,
  AddonMedia media,
  NetworkAddon addon,
) =>
    isReadingMedia(item) &&
    addon.canRead(media.type) &&
    MediaIdentity(
      establishedAddonIds(item),
      scope: 'library',
      id: item.id,
    ).matches(MediaIdentity(media.externalIds, scope: addon.key, id: media.id));

class _AddonTitlePageState extends ConsumerState<AddonTitlePage> {
  final AddonCancellation _cancellation = AddonCancellation();
  late final AddonLibrary _library = AddonLibrary(
    ref.read(addonProtocolProvider),
    widget.addon,
    _cancellation,
    policy: AddonContentPolicy.fromPolicy(
      ref.read(metadataContentPolicyProvider),
    ),
  );
  late Future<AddonMedia> _media = _loadMedia();
  Future<AddonMedia> _loadMedia({bool refresh = false}) => _library.metadata(
    widget.preview,
    refresh: refresh,
    extended: widget.extended,
    verifiedLibraryTitle:
        widget.libraryManga != null &&
        ref
            .read(metadataContentPolicyProvider)
            .allowsInstalledAddonSources(widget.libraryManga!),
  );
  late Future<List<AddonJson>> _chapters = _loadChapters();
  Future<List<AddonJson>> _loadChapters({bool refresh = false}) => _library
      .resource(
        'chapters',
        widget.preview.type,
        widget.preview.id,
        refresh: refresh,
        extended: true,
      )
      .then((response) => addonObjects(response['chapters']));
  AddonCancellation? _playback;
  bool get _busy => _playback != null;

  @override
  void initState() {
    super.initState();
    if (widget.resume case final offer?) {
      // A failed load shows its own Retry, and the list stays usable.
      _continueWith(offer).ignore();
    }
  }

  Future<void> _continueWith(ResumeOffer offer) async {
    final choice = offer.choice;
    final media = await _media;
    if (!mounted) return;
    if (widget.libraryManga == null) {
      final episode = AddonEpisode.fromMedia(media)
          .where(
            (entry) =>
                entry.season == choice.season && entry.number == offer.number,
          )
          .singleOrNull;
      if (episode != null) await _play(media, episode, resume: choice);
      return;
    }
    final chapters = await _chapters;
    if (!mounted) return;
    final saved = await _checkpoints(
      media,
      chapters,
      ref.read(readerRepositoryProvider),
    );
    if (!mounted) return;
    final usable = [
      for (final chapter in chapters)
        if (_chapterAvailable(media, chapter)) chapter,
    ];
    var index = usable.indexWhere(
      (chapter) => choice.entry.isEmpty
          ? _portableChapter(chapter, chapters) == choice.number
          : choice.isEntry(resumeEntryKey(chapter['id'] as String)),
    );
    if (index < 0) return;
    if (choice.chapterFinished) index++;
    if (index >= usable.length) return;
    final id = usable[index]['id'] as String;
    final point = choice.hint == null
        ? null
        : ref
              .read(resumeChoicesProvider)
              .point(resumeTitle(widget.libraryManga!).key);
    final page = point != null && point.part == choice.number
        ? point.offset
        : choice.page;
    await _openChapter(
      media,
      id,
      addonText(usable[index]['name']) ?? id,
      choice.chapterFinished
          ? 0
          : saved?.length == 2 && saved!.first == id
          ? int.tryParse(saved.last) ?? page
          : page,
      chapters: chapters,
    );
  }

  void _rememberReading(
    MediaItem item,
    List<ReaderChapter> entries,
    int index,
    String chapterId,
    double? number,
    int page,
    int pages,
    double progress,
  ) => ref
      .read(resumeChoicesProvider)
      .save(
        item.type,
        item.id,
        ResumeChoice(
          addon: widget.addon.key,
          addonName: widget.addon.manifest.name,
          title: widget.preview,
          extended: widget.extended,
          number: number ?? 0,
          entry: resumeEntryKey(chapterId),
          label: entries[index].title,
          page: page,
          pages: pages,
          read: progress,
          next: index + 1 < entries.length ? entries[index + 1].title : '',
        ),
        ids: item.externalIds,
      )
      .ignore();

  Future<List<String>?>? _checkpoint;
  ReaderRepository? _checkpointRepo;
  bool _hasExactPosition = false;

  String get _checkpointKey =>
      'network_addon_reader.${base64Url.encode(utf8.encode(jsonEncode([widget.addon.key, widget.preview.type, widget.preview.id])))}';

  Future<List<String>?> _checkpoints(
    AddonMedia media,
    List<AddonJson> chapters,
    ReaderRepository? repo,
  ) {
    if (!identical(repo, _checkpointRepo)) {
      _checkpointRepo = repo;
      _checkpoint = null;
    }
    return _checkpoint ??= _readCheckpoint(media, chapters, repo);
  }

  Future<List<String>?> _readCheckpoint(
    AddonMedia media,
    List<AddonJson> chapters,
    ReaderRepository? repo,
  ) async {
    _hasExactPosition = false;
    if (repo != null) {
      final book = readerId([
        'extended',
        widget.addon.key,
        media.type,
        media.id,
      ]);
      try {
        if (repo.supported) {
          await repo.prepare(book).timeout(const Duration(seconds: 2));
        }
        final latest = await repo.read(book, 'position');
        final point = ReaderPosition.parse(latest);
        if (point != null) {
          final match = chapters
              .where(
                (row) =>
                    row['id'] is String &&
                    readerId(row['id'] as String) == latest?['slot'],
              )
              .singleOrNull;
          if (match != null && identical(repo, _checkpointRepo)) {
            _hasExactPosition = true;
            return [match['id'] as String, '${point.page}'];
          }
        }
      } on Object {
        // Older clients and unavailable storage retain coarse checkpoints.
      }
    }
    final preferences = await SharedPreferences.getInstance();
    return preferences.getStringList(
      repo?.checkpointKey(preferences, _checkpointKey) ?? _checkpointKey,
    );
  }

  bool _canUseReader(AddonMedia media) {
    final canonical = widget.libraryManga;
    final content = ref.read(metadataContentPolicyProvider);
    if (canonical != null &&
        (!content.allowsInstalledAddonSources(canonical) ||
            (content.isProviderDesignated(canonical) &&
                !_matchesLibraryReadingTitle(
                  canonical,
                  media,
                  widget.addon,
                )))) {
      return false;
    }
    final addons = ref.read(universalAddonsProvider).value;
    final current = addons == null
        ? widget.addon
        : addons.where((addon) => addon.key == widget.addon.key).firstOrNull;
    return widget.extended &&
        current?.canRead(media.type) == true &&
        current!.url == widget.addon.url &&
        current.allowLocal == widget.addon.allowLocal;
  }

  bool _chapterAvailable(AddonMedia media, AddonJson chapter) {
    final id = chapter['id'];
    if (id is! String || !safeAddonRouteValue(id)) return false;
    final labels = [
      media.rating,
      AddonContentPolicy.rating(chapter['classification']),
    ];
    final canonical = widget.libraryManga;
    return canonical != null &&
            _matchesLibraryReadingTitle(canonical, media, widget.addon)
        ? _library.policy.allowsTransport(labels)
        : _library.allows(labels);
  }

  Future<void> _openChapter(
    AddonMedia media,
    String id,
    String label,
    int page, {
    required List<AddonJson> chapters,
  }) async {
    if (!_canUseReader(media)) return;
    final usable = chapters
        .where((chapter) => _chapterAvailable(media, chapter))
        .toList();
    final index = usable.indexWhere((chapter) => chapter['id'] == id);
    if (index < 0 ||
        usable.where((chapter) => chapter['id'] == id).length != 1) {
      return;
    }
    final canonical = widget.libraryManga;
    final bool matches =
        canonical != null &&
        _matchesLibraryReadingTitle(canonical, media, widget.addon);
    final checkpointOwner = ref.read(readerRepositoryProvider);
    var current = index;
    final entries = [
      for (final c in usable)
        ReaderChapter(
          c['id'] as String,
          addonText(c['name']) ?? c['id'] as String,
          group: c['volume']?.toString() ?? '',
          translation: addonText(c['language']) ?? '',
        ),
    ];
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        builder: (readerContext) => ReaderHost(
          child: StatefulBuilder(
            builder: (route, change) {
              final selected = current;
              final chapter = usable[selected];
              final chapterId = chapter['id'] as String;
              final trackerChapter = _trackerChapter(chapter, chapters);
              final part = _portableChapter(chapter, chapters);
              void select(int target) {
                if (!mounted ||
                    !route.mounted ||
                    !_canUseReader(media) ||
                    !_chapterAvailable(media, usable[target])) {
                  return;
                }
                change(() => current = target);
              }

              return _AddonReader(
                key: ValueKey(selected),
                addon: widget.addon,
                media: media,
                chapter: chapterId,
                source: ReaderSourceAdapter(
                  identity: [
                    'extended',
                    widget.addon.key,
                    media.type,
                    media.id,
                  ],
                  title: media.title,
                  chapters: entries,
                  index: selected,
                  select: select,
                  sources: () => Navigator.pop(readerContext),
                ),
                chapterRating: AddonContentPolicy.rating(
                  chapter['classification'],
                ),
                libraryMedia: canonical,
                verifiedLibraryTitle: matches,
                label: selected == index ? label : entries[selected].title,
                initialPage: selected == index ? page : 0,
                previousChapter: selected > 0
                    ? () => select(selected - 1)
                    : null,
                nextChapter: selected + 1 < usable.length
                    ? () => select(selected + 1)
                    : null,
                trackerChapter: matches ? trackerChapter : null,
                onPosition: (int page, int pages, double progress) {
                  if (canonical == null || !mounted) return;
                  _rememberReading(
                    canonical,
                    entries,
                    selected,
                    chapterId,
                    part,
                    page,
                    pages,
                    progress,
                  );
                },
                onPage: (int index) async {
                  if (!mounted ||
                      !identical(
                        ref.read(readerRepositoryProvider),
                        checkpointOwner,
                      )) {
                    return;
                  }
                  final identity = ref.read(mirushinIdProvider);
                  final owner = identity?.user?.id;
                  final preferences = await SharedPreferences.getInstance();
                  if (checkpointOwner != null) {
                    await checkpointOwner.saveCheckpoint(
                      preferences,
                      _checkpointKey,
                      [chapterId, '$index'],
                    );
                  } else {
                    await preferences.setStringList(_checkpointKey, [
                      chapterId,
                      '$index',
                    ]);
                  }
                  if (mounted &&
                      matches &&
                      part != null &&
                      owner != null &&
                      identity?.user?.id == owner &&
                      identical(identity, ref.read(mirushinIdProvider))) {
                    await identity?.recordPoint(
                      resumeKey(canonical.type, canonical.externalIds),
                      (season: 0, part: part, offset: index),
                      sourceHint: widget.addon.sourceHint,
                    );
                  }
                },
              );
            },
          ),
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _checkpoint = null);
  }

  @override
  void dispose() {
    _playback?.cancel();
    _cancellation.cancel();
    super.dispose();
  }

  Future<void> _play(
    AddonMedia media,
    AddonEpisode episode, {
    ResumeChoice? resume,
  }) async {
    if (_busy) return;
    final NetworkAddon addon = widget.addon;
    final MediaItem? watchItem = widget.watchItem;
    final AddonMedia preview = widget.preview;
    final bool extended = widget.extended;
    final bool embedded = widget.embedded;
    Object tagOf(AddonEpisode episode) =>
        ('catalog', addon.key, media.id, episode.id);
    void showTitle(NavigatorState pages) {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) return;
      pages
          .push<void>(
            MaterialPageRoute<void>(
              builder: (_) => AddonTitlePage(
                addon: addon,
                preview: preview,
                extended: extended,
              ),
            ),
          )
          .ignore();
    }

    final PlayerHost host = ref.read(playerHostProvider.notifier);
    if (host.show(tagOf(episode))) return;
    // The page can be closed while the small player goes on to an episode.
    final container = ProviderScope.containerOf(context, listen: false);
    final protocol = _library.protocol;
    PlayerHandoff? handoff;
    PlayerNextEpisodeResult? playing;
    final attempt = AddonCancellation();
    setState(() => _playback = attempt);
    final List<NetworkAddon> addons =
        ref.read(universalAddonsProvider).value ?? [widget.addon];
    try {
      Future<TorrentCompanion?>? torrent;
      var selectedEpisode = episode;
      var fullscreen = false;
      final List<AddonEpisode> episodes = AddonEpisode.fromMedia(media);
      while ((mounted || handoff != null) && !attempt.isCancelled) {
        final result =
            await AddonPlayback(
              protocol,
              addons,
              attempt,
              policy: container.read(metadataContentPolicyProvider),
              initializeTorrent: () => torrent ??= mounted
                  ? authorizeTorrentPlayback(context, ref)
                  : Future.value(),
            ).resolve(
              addon,
              media,
              selectedEpisode,
              preferredAddonKey: embedded ? addon.key : null,
            );
        if ((!mounted && handoff == null) || attempt.isCancelled) return;
        if (result.item != null) {
          final resumed = resume == null
              ? null
              : resumedServer(result.item!.servers, resume);
          resume = null;
          // Nobody is asked in the small player: the stream most like the last
          // one goes on.
          final chosen = handoff != null
              ? result.item!.startingWith(
                  similarServer(result.item!.servers, playing?.serverTitle) ??
                      result.item!.servers.first,
                )
              : resumed != null
              ? result.item!.startingWith(resumed)
              : await chooseAddonStream(context, result.item!);
          if (chosen == null ||
              (!mounted && handoff == null) ||
              attempt.isCancelled ||
              !chosen.allowedBy(
                container.read(metadataContentPolicyProvider),
              )) {
            return;
          }
          if (watchItem != null &&
              (handoff == null || host.isWaiting(handoff))) {
            final item = watchItem;
            container
                .read(resumeChoicesProvider)
                .save(
                  item.type,
                  item.id,
                  ResumeChoice(
                    addon: addon.key,
                    addonName: addon.manifest.name,
                    title: preview,
                    extended: extended,
                    progressId: chosen.id,
                    season: selectedEpisode.season,
                    number: selectedEpisode.number.toDouble(),
                    stream: chosen.servers.first.name,
                  ),
                  ids: item.externalIds,
                )
                .ignore();
          }
          final args = DirectPlayerRouteArgs(
            item: chosen,
            startInFullscreen: fullscreen,
            pickedFor: watchItem,
            showTitle: showTitle,
          );
          final Object? selection;
          if (handoff != null) {
            selection = await host.open(
              args,
              tag: tagOf(selectedEpisode),
              handoff: handoff,
            );
            handoff = playerHandoffOf(selection);
            if (handoff == null) return;
          } else {
            // From here the page is free: another episode can be picked while
            // the player is small, and closing the page leaves it playing.
            setState(() => _playback = null);
            if (!context.mounted) return;
            selection = await openPlayer(
              context,
              args,
              tag: tagOf(selectedEpisode),
            );
            handoff = playerHandoffOf(selection);
            if (handoff == null && selection != null) {
              if (!mounted || _busy) return;
              setState(() => _playback = attempt);
            }
          }
          playing = selection is PlayerNextEpisodeResult ? selection : playing;
          if (selection is PlayerEpisodeSelectionResult) {
            final String href = selection.episodeHref;
            final List<AddonEpisode> matches = episodes
                .where((entry) => entry.selectionId == href)
                .toList();
            if (matches.length != 1) {
              host.abandon(handoff);
              break;
            }
            selectedEpisode = matches.single;
            fullscreen = selection.startInFullscreen;
            continue;
          }
          if (selection is PlayerNextEpisodeResult) {
            final int index = episodes.indexOf(selectedEpisode);
            // Episode objects can come from a different render of the title list.
            final int current = index < 0
                ? episodes.indexWhere((entry) => entry.id == selectedEpisode.id)
                : index;
            if (current < 0 || current + 1 >= episodes.length) {
              host.abandon(handoff);
              break;
            }
            selectedEpisode = episodes[current + 1];
            fullscreen = selection.startInFullscreen;
            continue;
          }
        } else if (!mounted || handoff != null) {
          return;
        } else if (result.external.isNotEmpty) {
          await showDialog<void>(
            context: context,
            builder: (BuildContext context) => SimpleDialog(
              title: Text(context.t('Open external stream')),
              children: [
                for (final Uri url in result.external.toSet())
                  SimpleDialogOption(
                    onPressed: () async {
                      if (await launchUrl(
                            url,
                            mode: LaunchMode.externalApplication,
                          ) &&
                          context.mounted) {
                        Navigator.pop(context);
                      }
                    },
                    child: Text(url.host),
                  ),
              ],
            ),
          );
        } else {
          _showError(
            context,
            result.unsupported > 0
                ? (kIsWeb
                      ? 'The browser needs a direct MP4 with CORS and no addon headers.'
                      : 'The addon returned stream types this build cannot play.')
                : 'No enabled addon returned a stream for this video.',
          );
        }
        break;
      }
    } on AddonException catch (error) {
      if (mounted && !attempt.isCancelled) _showError(context, error.message);
    } finally {
      host.abandon(handoff, failed: true);
      if (mounted && identical(_playback, attempt)) {
        setState(() => _playback = null);
      }
    }
  }

  Future<void> _downloadChapter(
    AddonMedia media,
    String id,
    String label,
    int ordinal,
    int? trackerChapter,
    bool? sourceAllowsDownload,
  ) async {
    if (!_canUseReader(media)) return;
    try {
      final added = await ref
          .read(downloadsProvider.notifier)
          .enqueueAddonChapter(
            addon: widget.addon,
            title: media,
            chapterId: id,
            chapterTitle: label,
            ordinal: ordinal,
            trackerChapter: trackerChapter,
            sourceAllowsDownload: sourceAllowsDownload,
            libraryManga: widget.libraryManga,
          );
      if (mounted) {
        _showError(
          context,
          added
              ? 'Added to Downloads'
              : 'This chapter is already in Downloads.',
        );
      }
    } on Object {
      if (mounted) _showError(context, 'Could not queue this chapter.');
    }
  }

  void _showError(BuildContext context, String error) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(context.l10n.message(error))));

  @override
  Widget build(BuildContext context) {
    ref.watch(managedTorrentEngineProvider);
    final contentPolicy = ref.watch(metadataContentPolicyProvider);
    final policy = AddonContentPolicy.fromPolicy(contentPolicy);
    final library = widget.libraryManga;
    final readerStore = widget.extended
        ? ref.watch(readerRepositoryProvider)
        : null;
    if (!policy.allowsTransport([widget.addon.rating]) ||
        (widget.preview.rating != AddonRating.unknown &&
            !policy.allows([widget.preview.rating])) ||
        (library != null &&
            !contentPolicy.allowsInstalledAddonSources(library))) {
      return const SizedBox.shrink();
    }

    final content = FutureBuilder<AddonMedia>(
      future: _media,
      builder: (BuildContext context, AsyncSnapshot<AddonMedia> snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: TextButton.icon(
              icon: const Icon(Icons.refresh_rounded),
              label: Text(context.t('Retry')),
              onPressed: () => setState(() {
                _media = _loadMedia(refresh: true);
              }),
            ),
          );
        }
        final AddonMedia? media = snapshot.data;
        if (media == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (!policy.allows([media.rating]) &&
            !(media.rating == AddonRating.unknown &&
                library != null &&
                contentPolicy.allowsInstalledAddonSources(library) &&
                _matchesLibraryReadingTitle(library, media, widget.addon))) {
          return const SizedBox.shrink();
        }
        return ListView(
          padding: widget.embedded
              ? EdgeInsets.zero
              : const EdgeInsets.all(AppSpacing.lg),
          children: [
            if (!widget.embedded && media.description.isNotEmpty)
              Text(media.description),
            if (_busy) ...[
              const LinearProgressIndicator(),
              TextButton(
                onPressed: () {
                  _playback?.cancel();
                  setState(() => _playback = null);
                },
                child: Text(context.t('Cancel')),
              ),
            ],
            if (widget.extended && widget.addon.canRead(media.type))
              FutureBuilder<List<AddonJson>>(
                future: _chapters,
                builder: (BuildContext context, AsyncSnapshot<List<AddonJson>> snapshot) {
                  if (snapshot.hasError) {
                    return TextButton.icon(
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(context.t('Retry')),
                      onPressed: () => setState(() {
                        _chapters = _loadChapters(refresh: true);
                      }),
                    );
                  }
                  if (!snapshot.hasData) {
                    return const LinearProgressIndicator();
                  }
                  if (snapshot.requireData.isEmpty) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.t(
                            'This edition has no available chapters. Try another result or source.',
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => setState(() {
                            _chapters = _loadChapters(refresh: true);
                          }),
                          icon: const Icon(Icons.refresh_rounded),
                          label: Text(context.t('Retry')),
                        ),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      FutureBuilder<List<String>?>(
                        future: _checkpoints(
                          media,
                          snapshot.data!,
                          readerStore,
                        ),
                        builder: (context, checkpoint) {
                          if (checkpoint.connectionState !=
                              ConnectionState.done) {
                            return const SizedBox.shrink();
                          }
                          var saved = checkpoint.data;
                          final canonical = widget.libraryManga;
                          if (!_hasExactPosition &&
                              canonical != null &&
                              _matchesLibraryReadingTitle(
                                canonical,
                                media,
                                widget.addon,
                              )) {
                            final point = ref
                                .read(mirushinIdProvider)
                                ?.resumePoint(
                                  resumeKey(
                                    canonical.type,
                                    canonical.externalIds,
                                  ),
                                );
                            if (point != null) {
                              final candidates = snapshot.data!.where(
                                (row) =>
                                    _portableChapter(row, snapshot.data!) ==
                                    point.part,
                              );
                              if (candidates.length == 1) {
                                saved = [
                                  '${candidates.single["id"]}',
                                  '${point.offset}',
                                ];
                              }
                            }
                          }
                          final selected = saved;
                          if (selected == null || selected.length != 2) {
                            return const SizedBox.shrink();
                          }
                          final int? page = int.tryParse(selected[1]);
                          final matches = snapshot.data!.where(
                            (chapter) =>
                                chapter['id'] == selected[0] &&
                                safeAddonRouteValue(selected[0]) &&
                                _library.allows([
                                  media.rating,
                                  AddonContentPolicy.rating(
                                    chapter['classification'],
                                  ),
                                ]),
                          );
                          if (page == null || page < 0 || matches.length != 1) {
                            return const SizedBox.shrink();
                          }
                          return SourceChapterTile(
                            label:
                                addonText(matches.single['name']) ??
                                selected[0],
                            number: matches.single['number']?.toString() ?? '',
                            resume: true,
                            onTap: () => _openChapter(
                              media,
                              selected[0],
                              addonText(matches.single['name']) ?? selected[0],
                              page,
                              chapters: snapshot.data!,
                            ),
                          );
                        },
                      ),
                      for (final (ordinal, chapter) in snapshot.data!.indexed)
                        if (_library.allows([
                          media.rating,
                          AddonContentPolicy.rating(chapter['classification']),
                        ]))
                          if (addonText(chapter['id']) case final String id
                              when safeAddonRouteValue(id))
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.sm,
                              ),
                              child: SourceChapterTile(
                                label: addonText(chapter['name']) ?? id,
                                number:
                                    (chapter['number'] ??
                                            chapter['trackerChapter'] ??
                                            ordinal + 1)
                                        .toString(),
                                trailing:
                                    policy.distribution
                                            .allowsAddonDownloadClaim(
                                              sourceAllows:
                                                  chapter['downloadAllowed'] ==
                                                  true,
                                              sourceDenies:
                                                  chapter['downloadAllowed'] ==
                                                  false,
                                            ) &&
                                        !kIsWeb &&
                                        downloadableAddonId(media.id) &&
                                        downloadableAddonId(id)
                                    ? IconButton(
                                        icon: const Icon(
                                          Icons.download_outlined,
                                        ),
                                        tooltip: context.t('Download chapter'),
                                        onPressed: () => _downloadChapter(
                                          media,
                                          id,
                                          addonText(chapter['name']) ?? id,
                                          ordinal + 1,
                                          _trackerChapter(
                                            chapter,
                                            snapshot.data!,
                                          ),
                                          switch (chapter['downloadAllowed']) {
                                            final bool allowed => allowed,
                                            _ => null,
                                          },
                                        ),
                                      )
                                    : null,
                                onTap: () => _openChapter(
                                  media,
                                  id,
                                  addonText(chapter['name']) ?? id,
                                  0,
                                  chapters: snapshot.data!,
                                ),
                              ),
                            ),
                    ],
                  );
                },
              )
            else if (isAddonVideoType(media.type)) ...[
              if (AddonEpisode.fromMedia(media).isEmpty)
                Text(
                  context.t(
                    'Episode information is unavailable for this title.',
                  ),
                ),
              for (final episode in AddonEpisode.fromMedia(media))
                if (widget.embedded)
                  SourceResultTile(
                    title: context.l10n.numbered(episode.title),
                    selected: false,
                    subtitle:
                        episode.data['season'] is int &&
                            episode.data['episode'] is int
                        ? 'S${episode.season} · E${episode.number}'
                        : null,
                    onTap: _busy ? null : () => _play(media, episode),
                  )
                else
                  ListTile(
                    title: Text(context.l10n.numbered(episode.title)),
                    subtitle: const {'series', 'anime'}.contains(media.type)
                        ? Text('S${episode.season} · E${episode.number}')
                        : null,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _busy ? null : () => _play(media, episode),
                  ),
            ],
          ],
        );
      },
    );
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          policy.allows([widget.preview.rating])
              ? widget.preview.title
              : context.t('Details'),
        ),
      ),
      body: SafeArea(child: content),
    );
  }

  double? _portableChapter(AddonJson chapter, List<AddonJson> all) {
    num? part(AddonJson row) {
      final raw = row['number'] ?? row['trackerChapter'];
      return raw is num ? raw : double.tryParse('$raw');
    }

    final n = part(chapter);
    if (n == null ||
        !n.isFinite ||
        n < 0 ||
        all.where((row) => part(row) == n).length != 1) {
      return null;
    }
    return n.toDouble();
  }

  int? _trackerChapter(AddonJson chapter, List<AddonJson> all) {
    final number = chapter['trackerChapter'];
    if (number is! int ||
        number < 1 ||
        all.where((row) => row['trackerChapter'] == number).length != 1) {
      return null;
    }
    return number;
  }
}

class _AddonReader extends ConsumerStatefulWidget {
  const _AddonReader({
    super.key,
    required this.source,
    required this.addon,
    required this.media,
    required this.chapter,
    required this.chapterRating,
    this.libraryMedia,
    required this.verifiedLibraryTitle,
    required this.label,
    required this.initialPage,
    required this.onPage,
    required this.onPosition,
    this.trackerChapter,
    this.previousChapter,
    this.nextChapter,
  });

  final NetworkAddon addon;
  final AddonMedia media;
  final String chapter;
  final ReaderSourceAdapter source;
  final AddonRating chapterRating;
  final MediaItem? libraryMedia;
  final bool verifiedLibraryTitle;
  final String label;
  final int initialPage;
  final Future<void> Function(int page) onPage;
  final void Function(int page, int pages, double progress) onPosition;
  final int? trackerChapter;
  final VoidCallback? previousChapter;
  final VoidCallback? nextChapter;

  @override
  ConsumerState<_AddonReader> createState() => _AddonReaderState();
}

class _AddonReaderState extends ConsumerState<_AddonReader> {
  final AddonCancellation _cancellation = AddonCancellation();
  Set<AddonRating> _pageClassifications = const {};
  late final AddonLibrary _library = AddonLibrary(
    ref.read(addonProtocolProvider),
    widget.addon,
    _cancellation,
    policy: AddonContentPolicy.fromPolicy(
      ref.read(metadataContentPolicyProvider),
    ),
  );
  late Future<List<Uri>> _urls = _fetch();
  Future<List<Uri>> _fetch() => addonChapterPages(
    _library,
    widget.media,
    widget.chapter,
    verifiedLibraryTitle: widget.verifiedLibraryTitle,
    onClassifications: (ratings) => _pageClassifications = ratings,
  );

  @override
  void dispose() {
    _cancellation.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = ref.watch(metadataContentPolicyProvider);
    final policy = AddonContentPolicy.fromPolicy(content);
    final canonical = widget.libraryMedia;
    if (_cancellation.isCancelled ||
        !policy.allowsTransport([widget.addon.rating, widget.chapterRating]) ||
        !(policy.allows([widget.media.rating]) ||
            (widget.media.rating == AddonRating.unknown &&
                widget.verifiedLibraryTitle &&
                canonical != null &&
                content.allowsInstalledAddonSources(canonical))) ||
        !policy.allows(_pageClassifications) ||
        (canonical != null &&
            !content.allowsInstalledAddonSources(canonical))) {
      _cancellation.cancel();
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Text(context.t('Reading stopped due to content settings.')),
        ),
      );
    }
    final repository = ref.watch(readerRepositoryProvider);
    final tracking = readerTracking(ref, canonical, widget.trackerChapter);
    return FutureBuilder<List<Uri>>(
      future: _urls,
      builder: (context, snapshot) {
        if (!policy.allows(_pageClassifications)) {
          _cancellation.cancel();
          return Scaffold(
            appBar: AppBar(),
            body: Center(
              child: Text(
                context.t('Reading stopped due to content settings.'),
              ),
            ),
          );
        }
        final urls = snapshot.data;
        if (urls == null) {
          return Scaffold(
            appBar: AppBar(title: Text(widget.label)),
            body: Center(
              child: snapshot.hasError
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(context.t('Could not open this chapter.')),
                        FilledButton.tonalIcon(
                          onPressed: () => setState(() => _urls = _fetch()),
                          icon: const Icon(Icons.refresh_rounded),
                          label: Text(context.t('Retry')),
                        ),
                      ],
                    )
                  : const CircularProgressIndicator(),
            ),
          );
        }
        return AddonPageReader(
          prefetch: true,
          key: ObjectKey(repository),
          source: widget.source,
          repository: repository,
          title: widget.label,
          load: (index, token) => _library.protocol.transport.image(
            urls[index],
            allowLocal: widget.addon.permitsLocal(urls[index]),
            cancellation: token,
          ),
          count: urls.length,
          rtl: widget.media.direction == 'rtl',
          initialPage: widget.initialPage,
          read: (index) => _library.protocol.transport.image(
            urls[index],
            allowLocal: widget.addon.permitsLocal(urls[index]),
            cancellation: _cancellation,
          ),
          onPage: widget.onPage,
          onPosition: (page, progress) =>
              widget.onPosition(page, urls.length, progress),
          onFinish: tracking?.finish,
          autoFinish: tracking?.enabled ?? false,
          progressControl: tracking == null
              ? null
              : const ReaderAutoProgressSwitch(),
          previousChapter: widget.previousChapter,
          nextChapter: widget.nextChapter,
        );
      },
    );
  }
}
