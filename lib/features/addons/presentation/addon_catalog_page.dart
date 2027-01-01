import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/media_item.dart';
import '../../downloads/application/downloaded_reading.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../downloads/domain/download_models.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/portable_journal.dart';
import '../../player/application/player_host.dart';
import '../../player/domain/player_models.dart';
import '../../player/presentation/player_host_layer.dart';
import '../../reader/reader_discord.dart';
import '../../reader/reader_document.dart';
import '../../reader/reader_repository.dart';
import '../../reader/reader_route.dart';
import '../../reader/reader_tracking.dart';
import '../../reader/reader_translation_picker.dart';
import '../../watch/application/resume_choice.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_chapter.dart';
import '../application/addon_playback.dart';
import '../application/addon_shortcut.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../domain/chapter_progress.dart';
import '../protocol/addon_download_target.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/media_identity.dart';
import '../protocol/torrent_source.dart';
import 'addon_page_reader.dart';
import 'chapter_picker_list.dart';
import 'source_selection_widgets.dart';
import 'stream_ready_sheet.dart';
import 'torrent_playback_consent.dart';

/// Only the installation key and a public title ID may leave this screen.
/// Configured manifest URLs, addon result IDs and requests can contain secrets.
Future<void> openAddonCatalog(
  BuildContext context,
  NetworkAddon addon, {
  MediaItem? item,
  bool reading = false,
}) {
  if (GoRouter.maybeOf(context) != null &&
      RegExp(r'^[a-f0-9]{64}$').hasMatch(addon.key) &&
      (item == null || AppRoutes.isCatalogTitle(item.id))) {
    final uri = Uri(
      path: '/addons/catalog/${addon.key}',
      queryParameters: item == null
          ? null
          : {'title': item.id, if (reading) 'reading': '1'},
    );
    return context.push<void>(uri.toString(), extra: item);
  }
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => AddonCatalogPage(
        addon: addon,
        readingOnly: reading,
        libraryManga: reading ? item : null,
        searchFor: reading ? null : item,
      ),
    ),
  );
}

class InstalledCatalogPage extends ConsumerWidget {
  const InstalledCatalogPage({
    super.key,
    required this.addonKey,
    required this.titleId,
    required this.reading,
    this.initialItem,
  });

  final String addonKey;
  final String? titleId;
  final bool reading;
  final MediaItem? initialItem;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final installed = ref.watch(universalAddonsProvider);
    final addon = installed.value
        ?.where((a) => a.enabled && a.key == addonKey)
        .firstOrNull;
    final id = titleId;
    final fallback = id != null && AppRoutes.isCatalogTitle(id)
        ? AppRoutes.watchPath(id)
        : AppRoutes.addons;
    final details =
        addon != null &&
            id != null &&
            AppRoutes.isCatalogTitle(id) &&
            initialItem?.id != id
        ? ref.watch(mediaDetailsProvider(id))
        : null;
    final item = initialItem?.id == id ? initialItem : details?.value;
    if (addon == null || (id != null && item == null)) {
      return Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: () => goBackOrGo(context, fallback)),
        ),
        body: Center(
          child: installed.isLoading || details?.isLoading == true
              ? const CircularProgressIndicator()
              : Text(
                  context.t(
                    addon == null
                        ? 'No matching addons'
                        : 'Details unavailable',
                  ),
                ),
        ),
      );
    }
    return AddonCatalogPage(
      key: ValueKey((addon.key, id, reading)),
      addon: addon,
      readingOnly: reading,
      libraryManga: reading ? item : null,
      searchFor: reading ? null : item,
    );
  }
}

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
    final back = BackButton(
      onPressed: () => goBackOrGo(
        context,
        _subject == null ? AppRoutes.addons : AppRoutes.watchPath(_subject!.id),
      ),
    );
    final canonical = widget.libraryManga;
    if (canonical != null &&
        !ref
            .watch(metadataContentPolicyProvider)
            .allowsInstalledAddonSources(canonical)) {
      return Scaffold(
        appBar: AppBar(leading: back),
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
        appBar: AppBar(leading: back),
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
        appBar: AppBar(leading: back, title: Text(widget.addon.manifest.name)),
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
      appBar: AppBar(leading: back, title: Text(widget.addon.manifest.name)),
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

typedef _ChapterState = ({List<String>? saved, int? changed, Set<String> done});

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
  ReaderTranslation? _translation;
  bool _askedForTranslation = false;
  Set<String>? _selectedChapters;
  bool _queueingChapters = false;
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
    final owner = ref.read(readerRepositoryProvider);
    final local = await _checkpoints(media, chapters, owner);
    if (!mounted || !identical(owner, ref.read(readerRepositoryProvider))) {
      return;
    }
    final saved = local.saved;
    final rows = _chapterRows(media, chapters);
    // Older offline readers did not update the title card. A newer exact
    // checkpoint can supersede that card, never an explicit tracker or
    // other-device target.
    final useCheckpoint =
        saved != null &&
        local.changed != null &&
        choice.hint == null &&
        choice.entry.isNotEmpty &&
        !choice.isEntry(resumeEntryKey(saved.first)) &&
        local.changed! ~/ Duration.microsecondsPerMinute >= choice.saved;
    final match = chapters.where((chapter) {
      final id = chapter['id'];
      if (useCheckpoint) return id == saved.first;
      return choice.entry.isEmpty
          ? addonChapterNumber(chapter) == choice.number
          : id is String && choice.isEntry(resumeEntryKey(id));
    }).singleOrNull;
    final index = rows.indexWhere((e) => identical(e.$2, match));
    if (index < 0) return;
    final finished = useCheckpoint
        ? local.done.contains(readerId(saved.first))
        : choice.chapterFinished;
    final target = finished ? _adjacent(rows, index, 1) : index;
    if (target == null) return;
    final chapter = rows[target].$2;
    final id = chapter['id'] as String;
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
      addonText(chapter['name']) ?? id,
      finished
          ? 0
          : saved?.length == 2 && saved!.first == id
          ? int.tryParse(saved.last) ?? page
          : page,
      chapters: chapters,
    );
  }

  void _rememberReading(
    MediaItem item,
    ReaderChapter current,
    ReaderChapter? next,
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
          label: current.title,
          page: page,
          pages: pages,
          read: progress,
          next: next?.title ?? '',
        ),
        ids: item.externalIds,
      )
      .ignore();

  Future<_ChapterState>? _checkpoint;
  ReaderRepository? _checkpointRepo;
  ReaderTranslation? _checkpointTranslation;

  ReaderEdition _edition(AddonMedia media) =>
      (addon: widget.addon.key, type: media.type, title: media.id);

  String get _checkpointKey => _edition(widget.preview).checkpointKey;

  Future<_ChapterState> _checkpoints(
    AddonMedia media,
    List<AddonJson> chapters,
    ReaderRepository? repo,
  ) {
    if (!identical(repo, _checkpointRepo) ||
        _checkpointTranslation != _translation) {
      _checkpointRepo = repo;
      _checkpointTranslation = _translation;
      _checkpoint = null;
    }
    return _checkpoint ??= _readCheckpoint(media, chapters, repo);
  }

  Future<_ChapterState> _readCheckpoint(
    AddonMedia media,
    List<AddonJson> chapters,
    ReaderRepository? repo,
  ) async {
    Set<String> done = const {};
    final edition = _edition(media);
    final key = edition.checkpointKey;
    if (repo != null) {
      final book = edition.book;
      final rows = _chapterRows(media, chapters);
      final variants = _variants(rows);
      final visible = variants.indices(_choice(variants));
      try {
        if (offlineDownloadsAvailable) {
          final libraryId = widget.libraryManga?.id;
          // Entering through the addon catalog provides no library ID. Read
          // the local registry without starting the download queue.
          List<DownloadedEpisode> registered = const [];
          if (libraryId == null) {
            try {
              registered = await ref.read(downloadStoreProvider).load();
            } on Object {
              // The original addon and file keys are still deterministic.
            }
          }
          await edition.adoptDownloads(
            repo,
            libraryId,
            chapters.map((row) => row['id']).whereType<String>(),
            registered: registered,
          );
        }
        await repo.prepareForReading(book);
        await repo.ready();
        done = await repo.completedChapters(book);
        // A different translation may have been read more recently. Offer
        // the last position among the chapters that can actually be opened.
        final positions = await repo.list(
          book,
          'position',
          includeChanged: true,
        );
        if (positions.isNotEmpty && identical(repo, _checkpointRepo)) {
          final ids = {
            for (final i in visible)
              readerId(rows[i].$2['id'] as String): rows[i].$2['id'] as String,
          };
          for (final row in positions) {
            final id = ids[row['slot']];
            final point = ReaderPosition.parse(row);
            if (id != null && point != null) {
              return (
                saved: [id, '${point.page}'],
                changed: row['changed'] as int,
                done: done,
              );
            }
          }
        }
      } on Object {
        // Older clients and unavailable storage retain coarse checkpoints.
      }
    }
    final preferences = await SharedPreferences.getInstance();
    return (
      saved:
          preferences.getStringList(
            repo?.checkpointKey(preferences, key) ?? key,
          ) ??
          (offlineDownloadsAvailable
              ? edition.legacyPage(
                  preferences,
                  repo,
                  chapters.map((c) => c['id']).whereType<String>(),
                )
              : null),
      changed: null,
      done: done,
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

  List<(int, AddonJson)> _chapterRows(AddonMedia media, List<AddonJson> all) {
    final ids = <Object?, int>{};
    for (final row in all) {
      ids[row['id']] = (ids[row['id']] ?? 0) + 1;
    }
    return all.indexed
        .where((e) => ids[e.$2['id']] == 1 && _chapterAvailable(media, e.$2))
        .toList();
  }

  ReaderTranslation _variant(AddonJson row) =>
      readerTranslation(row['language'], row['translation']);

  String _translationLabel(BuildContext context, AddonJson row) {
    final value = _variant(row);
    if (value.language.isEmpty && value.team.isEmpty) return '';
    return readerTranslationLabel(context, value);
  }

  Object _chapterKey(AddonJson row) {
    final part = addonChapterNumber(row);
    return part != null && part.isFinite
        ? (row['volume']?.toString() ?? '', part)
        : row['id'] as String;
  }

  ReaderTranslations _variants(List<(int, AddonJson)> rows) =>
      ReaderTranslations(rows.map((e) => (_chapterKey(e.$2), _variant(e.$2))));

  ReaderTranslation? _choice(ReaderTranslations variants) =>
      variants.multiple && variants.options.containsKey(_translation)
      ? _translation
      : null;

  // Only pass other editions of the current and immediately adjacent chapter.
  // A break in source ordinals means an inaccessible or invalid row.
  int? _adjacent(List<(int, AddonJson)> rows, int index, int step) {
    final current = rows[index].$2;
    final start = _chapterKey(current);
    final variant = _variant(current);
    final a = addonChapterNumber(current);
    Object? next;
    int? candidate;
    for (var i = index + step; i >= 0 && i < rows.length; i += step) {
      final (ordinal, row) = rows[i];
      if (ordinal != rows[i - step].$1 + step) break;
      final key = _chapterKey(row);
      if (next != null && key != next) break;
      if (key == start) {
        if (_variant(row) == variant) return null;
        continue;
      }
      final b = addonChapterNumber(row);
      if (!adjacentChapterNumbers(
        a,
        b,
        step,
        volume: positiveChapterNumber(current['volume']),
        targetVolume: positiveChapterNumber(row['volume']),
      )) {
        return null;
      }
      next = key;
      if (_variant(row) != variant) continue;
      if (candidate != null) return null;
      candidate = i;
    }
    return candidate;
  }

  Future<void> _openChapter(
    AddonMedia media,
    String id,
    String label,
    int page, {
    required List<AddonJson> chapters,
  }) async {
    if (!_canUseReader(media)) return;
    final rows = _chapterRows(media, chapters);
    final trackers = _trackerChapters(chapters);
    final index = rows.indexWhere((e) => e.$2['id'] == id);
    final variants = _variants(rows);
    var choice = _choice(variants);
    var visible = variants.indices(choice);
    if (!visible.contains(index)) return;
    final canonical = widget.libraryManga;
    final bool matches =
        canonical != null &&
        _matchesLibraryReadingTitle(canonical, media, widget.addon);
    final checkpointOwner = ref.read(readerRepositoryProvider);
    var current = index;
    var entry = ReaderChapterEntry.resume;
    final entries = [
      for (final (_, c) in rows)
        ReaderChapter(
          c['id'] as String,
          addonText(c['name']) ?? c['id'] as String,
          group: c['volume']?.toString() ?? '',
          translation: _translationLabel(context, c),
        ),
    ];
    await Navigator.of(context, rootNavigator: true).push<void>(
      ReaderPageRoute<void>(
        builder: (readerContext) => ReaderHost(
          child: StatefulBuilder(
            builder: (route, change) {
              final selected = current;
              final chapter = rows[selected].$2;
              final previous = _adjacent(rows, selected, -1);
              final next = _adjacent(rows, selected, 1);
              final chapterId = chapter['id'] as String;
              final trackerChapter = trackers[chapter];
              final part = portableChapterNumber(chapter, chapters);
              void select(
                int target, {
                ReaderChapterEntry at = ReaderChapterEntry.resume,
              }) {
                if (!mounted ||
                    !route.mounted ||
                    !_canUseReader(media) ||
                    !_chapterAvailable(media, rows[target].$2)) {
                  return;
                }
                change(() {
                  current = target;
                  entry = at;
                });
              }

              void translate(ReaderTranslation value) {
                if (!mounted || !route.mounted || !_canUseReader(media)) return;
                final filtered = variants.indices(value);
                if (filtered.isEmpty) return;
                final target = filtered.contains(selected)
                    ? selected
                    : filtered
                          .where(
                            (i) =>
                                _chapterKey(rows[i].$2) == _chapterKey(chapter),
                          )
                          .singleOrNull;
                setState(() => _translation = value);
                // Let the reader choose a different chapter explicitly.
                if (target == null ||
                    !_chapterAvailable(media, rows[target].$2)) {
                  Navigator.pop(readerContext);
                  return;
                }
                change(() {
                  choice = value;
                  visible = filtered;
                  current = target;
                  entry = ReaderChapterEntry.resume;
                });
              }

              return _AddonReader(
                key: ValueKey(selected),
                addon: widget.addon,
                media: media,
                chapter: chapterId,
                chapterNumber: addonChapterNumber(chapter),
                source: ReaderSourceAdapter(
                  identity: _edition(media).identity,
                  title: media.title,
                  chapters: [for (final i in visible) entries[i]],
                  index: visible.indexOf(selected),
                  entry: entry,
                  select: (i) => select(visible[i]),
                  translations: variants.multiple
                      ? (
                          options: variants.options,
                          current: choice,
                          select: translate,
                        )
                      : null,
                  sources: () => Navigator.pop(readerContext),
                ),
                chapterRating: AddonContentPolicy.rating(
                  chapter['classification'],
                ),
                libraryMedia: canonical,
                verifiedLibraryTitle: matches,
                label: selected == index ? label : entries[selected].title,
                initialPage: selected == index ? page : 0,
                previousChapter: previous == null
                    ? null
                    : ({entry = ReaderChapterEntry.resume}) =>
                          select(previous, at: entry),
                nextChapter: next == null
                    ? null
                    : ({entry = ReaderChapterEntry.resume}) =>
                          select(next, at: entry),
                trackerChapter: matches ? trackerChapter : null,
                onPosition: (int page, int pages, double progress) {
                  if (canonical == null || !mounted) return;
                  _rememberReading(
                    canonical,
                    entries[selected],
                    next == null ? null : entries[next],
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

  Future<void> _downloadChapters(
    AddonMedia media,
    List<AddonJson> all,
    List<(int, AddonJson)> rows,
    Set<String> ids,
  ) async {
    if (ids.isEmpty || _queueingChapters) return;
    final selecting = _selectedChapters != null;
    setState(() => _queueingChapters = true);
    try {
      if (!_canUseReader(media)) {
        _showError(context, 'Could not queue this download.');
        return;
      }
      final trackers = _trackerChapters(all);
      final chapters = <AddonChapterDownload>[];
      for (final (ordinal, chapter) in rows) {
        final id = chapter['id'] as String;
        if (!ids.contains(id)) continue;
        chapters.add((
          chapterId: id,
          chapterTitle: [
            addonText(chapter['name']) ?? id,
            _translationLabel(context, chapter),
          ].where((part) => part.isNotEmpty).join(' — '),
          ordinal: ordinal + 1,
          sourceNumber: addonChapterNumber(chapter),
          trackerChapter: trackers[chapter],
          sourceAllowsDownload: switch (chapter['downloadAllowed']) {
            final bool allowed => allowed,
            _ => null,
          },
        ));
      }
      final added = await ref
          .read(downloadsProvider.notifier)
          .enqueueAddonChapters(
            addon: widget.addon,
            title: media,
            chapters: chapters,
            libraryManga: widget.libraryManga,
          );
      if (!mounted) return;
      if (!selecting) {
        _showError(
          context,
          added > 0
              ? 'Added to Downloads'
              : 'This chapter is already in Downloads.',
        );
      } else if (added == 0) {
        _showError(context, 'No new chapters to download.');
      } else {
        setState(() => _selectedChapters = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tf('Added to Downloads · {count}', {'count': added}),
            ),
          ),
        );
      }
    } on Object {
      if (mounted) _showError(context, 'Could not queue this download.');
    } finally {
      if (mounted) setState(() => _queueingChapters = false);
    }
  }

  Widget _downloadStatus(BuildContext context, DownloadStatus status) {
    final (icon, label) = switch (status) {
      DownloadStatus.queued => (Icons.schedule_rounded, context.t('Queued')),
      DownloadStatus.downloading => (
        Icons.downloading_rounded,
        context.t('Downloading'),
      ),
      DownloadStatus.completed => (
        Icons.download_done_rounded,
        context.t('Downloaded'),
      ),
      DownloadStatus.paused => (
        Icons.pause_circle_outline_rounded,
        context.t('Paused'),
      ),
      DownloadStatus.failed => (
        Icons.error_outline_rounded,
        context.t('Failed'),
      ),
    };
    return Tooltip(
      message: label,
      child: SizedBox.square(dimension: 48, child: Icon(icon)),
    );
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

    final existing = <String, DownloadStatus>{
      if (_selectedChapters != null)
        for (final entry in ref.watch(downloadsProvider))
          if (entry.kind == DownloadKind.manga &&
              entry.addonId == 'network:${widget.addon.key}' &&
              entry.episodeData['networkTitle'] == widget.preview.id &&
              entry.episodeData['networkType'] == widget.preview.type)
            if (entry.episodeData['networkChapter'] case final String id)
              id: entry.status,
    };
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
        if (widget.extended && widget.addon.canRead(media.type)) {
          return Padding(
            padding: widget.embedded
                ? EdgeInsets.zero
                : const EdgeInsets.all(AppSpacing.lg),
            child: _readingList(media, policy, readerStore, existing),
          );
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
            if (isAddonVideoType(media.type)) ...[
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

  Widget _readingList(
    AddonMedia media,
    AddonContentPolicy policy,
    ReaderRepository? readerStore,
    Map<String, DownloadStatus> existing,
  ) => FutureBuilder<List<AddonJson>>(
    future: _chapters,
    builder: (BuildContext context, AsyncSnapshot<List<AddonJson>> snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: TextButton.icon(
            icon: const Icon(Icons.refresh_rounded),
            label: Text(context.t('Retry')),
            onPressed: () => setState(() {
              _chapters = _loadChapters(refresh: true);
            }),
          ),
        );
      }
      if (!snapshot.hasData) {
        return const Center(child: LinearProgressIndicator());
      }
      if (snapshot.requireData.isEmpty) {
        return ListView(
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

      final all = snapshot.requireData;
      final canonical = widget.libraryManga;
      final verified =
          canonical != null &&
          _matchesLibraryReadingTitle(canonical, media, widget.addon);
      final numbers = sourceChapterNumbers(all);
      final allowed = _chapterRows(media, all);
      final variants = _variants(allowed);
      final choice = _choice(variants);
      final visible = variants.indices(choice);
      final rows = [for (final i in visible) allowed[i]];
      if (rows.isEmpty) {
        return Center(
          child: Text(
            context.t(
              'This edition has no available chapters. Try another result or source.',
            ),
          ),
        );
      }
      final downloadable = <String>{
        // Offline downloads require classified chapters even when a verified
        // library title can be read online without a source classification.
        if (offlineDownloadsAvailable &&
            downloadableAddonId(media.id) &&
            policy.allows([media.rating]))
          for (final (_, chapter) in rows)
            if (policy.allows([
                  AddonContentPolicy.rating(chapter['classification']),
                ]) &&
                policy.distribution.allowsAddonDownloadClaim(
                  sourceAllows: chapter['downloadAllowed'] == true,
                  sourceDenies: chapter['downloadAllowed'] == false,
                ) &&
                downloadableAddonId(chapter['id'] as String))
              chapter['id'] as String,
      };
      final available = downloadable.difference(existing.keys.toSet());
      final selected = _selectedChapters?.intersection(available);
      void toggle(String id) => setState(() {
        final selection = _selectedChapters!;
        if (!selection.add(id)) selection.remove(id);
      });

      return FutureBuilder<_ChapterState>(
        future: _checkpoints(media, all, readerStore),
        builder: (context, state) {
          final local = state.connectionState == ConnectionState.done
              ? state.data
              : null;
          var saved = local?.saved;
          if (local != null && local.changed == null && verified) {
            final point = ref
                .read(mirushinIdProvider)
                ?.resumePoint(resumeKey(canonical.type, canonical.externalIds));
            if (point != null) {
              final match = all
                  .where((c) => addonChapterNumber(c) == point.part)
                  .singleOrNull;
              if (match != null) saved = ['${match["id"]}', '${point.offset}'];
            }
          }
          final page = saved?.length == 2 ? int.tryParse(saved!.last) : null;
          final last = page == null || page < 0
              ? -1
              : rows.indexWhere((e) => e.$2['id'] == saved!.first);
          void open(int index) {
            final row = rows[index].$2;
            final id = row['id'] as String;
            _openChapter(
              media,
              id,
              addonText(row['name']) ?? id,
              index == last ? page! : 0,
              chapters: all,
            );
          }

          final list = ChapterPickerList(
            key: ValueKey(choice),
            showContinue: selected == null,
            item: verified ? canonical : null,
            header: !widget.embedded && media.description.isNotEmpty
                ? Text(media.description)
                : null,
            checkpoint: last < 0 ? null : last,
            chapters: [
              for (final (ordinal, row) in rows)
                (
                  number: numbers[ordinal],
                  volume: positiveChapterNumber(row['volume']),
                  done:
                      local != null &&
                      local.done.isNotEmpty &&
                      local.done.contains(readerId(row['id'] as String)),
                ),
            ],
            next: (i) {
              final next = _adjacent(allowed, visible[i], 1);
              if (next == null) return null;
              final position = visible.indexOf(next);
              return position < 0 ? null : position;
            },
            open: open,
            number: (i) =>
                (rows[i].$2['number'] ?? rows[i].$2['trackerChapter'])
                    ?.toString(),
            builder: (context, index, read, resume) {
              final (ordinal, chapter) = rows[index];
              final id = chapter['id'] as String;
              final enabled = !_queueingChapters && available.contains(id);
              final checked = selected?.contains(id) ?? false;
              final status = existing[id];
              return SourceChapterTile(
                label: [
                  addonText(chapter['name']) ?? id,
                  if (variants.multiple &&
                      (choice == null || choice.team == '*'))
                    _translationLabel(context, chapter),
                ].where((part) => part.isNotEmpty).join(' — '),
                number:
                    (chapter['number'] ??
                            chapter['trackerChapter'] ??
                            ordinal + 1)
                        .toString(),
                read: read,
                resume: resume,
                selected: checked,
                trailing: selected != null
                    ? status != null
                          ? _downloadStatus(context, status)
                          : Checkbox(
                              value: checked,
                              onChanged: enabled ? (_) => toggle(id) : null,
                            )
                    : downloadable.contains(id)
                    ? IconButton(
                        icon: const Icon(Icons.download_outlined),
                        tooltip: context.t('Download chapter'),
                        onPressed: enabled
                            ? () => _downloadChapters(media, all, rows, {id})
                            : null,
                      )
                    : null,
                onTap: selected == null
                    ? () => open(index)
                    : enabled
                    ? () => toggle(id)
                    : null,
              );
            },
          );
          if (!variants.multiple && downloadable.isEmpty) return list;
          Future<void> choose() async {
            final value = await chooseReaderTranslation(
              context,
              options: variants.options,
              current: choice,
            );
            if (mounted && value != null) setState(() => _translation = value);
          }

          if (variants.multiple &&
              !_askedForTranslation &&
              widget.resume == null &&
              choice == null) {
            _askedForTranslation = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted &&
                  ModalRoute.of(context)?.isCurrent == true) {
                choose();
              }
            });
          }
          void cancel() => setState(() => _selectedChapters = null);
          return PopScope(
            canPop: selected == null,
            onPopInvokedWithResult: (popped, _) {
              if (!popped && selected != null && !_queueingChapters) cancel();
            },
            child: Column(
              spacing: AppSpacing.sm,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: selected != null
                            ? Text(context.t('Select chapters to download.'))
                            : variants.multiple
                            ? ReaderTranslationButton(
                                current: choice,
                                onPressed: choose,
                              )
                            : Text(
                                context.t('Chapters'),
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                      ),
                    ),
                    if (selected != null)
                      IconButton(
                        onPressed: _queueingChapters ? null : cancel,
                        tooltip: context.t('Cancel'),
                        icon: const Icon(Icons.close_rounded),
                      )
                    else if (downloadable.isNotEmpty)
                      IconButton(
                        onPressed: _queueingChapters
                            ? null
                            : () => setState(
                                () => _selectedChapters = <String>{},
                              ),
                        tooltip: context.t('Download'),
                        icon: const Icon(Icons.download_rounded),
                      ),
                  ],
                ),
                Expanded(child: list),
                if (selected != null)
                  _chapterDownloadBar(
                    available,
                    selected,
                    () => _downloadChapters(media, all, rows, selected),
                  ),
              ],
            ),
          );
        },
      );
    },
  );

  Widget _chapterDownloadBar(
    Set<String> available,
    Set<String> selected,
    VoidCallback download,
  ) {
    final allSelected =
        selected.isNotEmpty && selected.length == available.length;
    return SafeArea(
      top: false,
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        children: [
          TextButton(
            onPressed: _queueingChapters || available.isEmpty
                ? null
                : () => setState(() {
                    _selectedChapters = allSelected ? <String>{} : available;
                  }),
            child: Text(context.t(allSelected ? 'Clear' : 'Select all')),
          ),
          FilledButton.icon(
            onPressed: _queueingChapters || selected.isEmpty ? null : download,
            icon: _queueingChapters
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_rounded, size: 18),
            label: Text('${context.t('Download')} ${selected.length}'),
          ),
        ],
      ),
    );
  }

  // A tracker number must be unique across the entire source, including
  // translations outside the current selection.
  Map<AddonJson, int> _trackerChapters(List<AddonJson> all) {
    final counts = <num, int>{};
    for (final chapter in all) {
      final number = chapter['trackerChapter'];
      if (number is num) counts[number] = (counts[number] ?? 0) + 1;
    }
    return {
      for (final chapter in all)
        if (chapter['trackerChapter'] case final int n
            when n > 0 && counts[n] == 1)
          chapter: n,
    };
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
    required this.chapterNumber,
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
  final num? chapterNumber;
  final MediaItem? libraryMedia;
  final bool verifiedLibraryTitle;
  final String label;
  final int initialPage;
  final Future<void> Function(int page) onPage;
  final void Function(int page, int pages, double progress) onPosition;
  final int? trackerChapter;
  final ReaderChapterTurn? previousChapter;
  final ReaderChapterTurn? nextChapter;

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
    final discord = readerDiscord(
      ref,
      media: canonical,
      matched: widget.verifiedLibraryTitle,
      sourceTitle: widget.media.title,
      chapter: widget.chapterNumber,
      ratings: [widget.addon.rating, widget.media.rating, widget.chapterRating],
    );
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
          discord: discord?.withPageRatings(_pageClassifications),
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
