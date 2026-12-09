import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/media_item.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../player/domain/player_models.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../application/addon_chapter.dart';
import '../application/addon_playback.dart';
import '../application/addon_reader_resume.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_download_target.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/media_identity.dart';
import 'addon_page_reader.dart';

class AddonCatalogPage extends ConsumerStatefulWidget {
  const AddonCatalogPage({super.key, required this.addon});

  final NetworkAddon addon;

  @override
  ConsumerState<AddonCatalogPage> createState() => _AddonCatalogPageState();
}

class _AddonCatalogPageState extends ConsumerState<AddonCatalogPage> {
  final GlobalKey<FormState> _form = GlobalKey<FormState>();
  final Map<String, String> _filters = {};
  final List<AddonMedia> _results = [];
  AddonCancellation _cancellation = AddonCancellation();
  late final catalogs = [
    for (final AddonCatalog catalog in widget.addon.manifest.catalogs)
      (catalog: catalog, extended: false),
    for (final AddonCatalog catalog
        in widget.addon.capabilities?.catalogs ?? const <AddonCatalog>[])
      (catalog: catalog, extended: true),
  ];
  int _catalog = 0;

  Set<String> get _directTypes => {
    ...widget.addon.manifest.typesFor('meta'),
    ...widget.addon.manifest.typesFor('stream'),
  };
  bool _busy = false;
  bool _hasSearched = false;
  bool _hasMore = false;
  int _offset = 0;
  String? _error;

  @override
  void dispose() {
    _cancellation.cancel();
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
    _form.currentState!.save();
    _cancellation.cancel();
    final AddonCancellation cancellation = _cancellation = AddonCancellation();
    final AddonProtocol protocol = ref.read(addonProtocolProvider);
    final (catalog: catalog, extended: extended) = catalogs[_catalog];
    final int offset = more ? _offset : 0;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final List<AddonMedia> results =
          await AddonLibrary(protocol, widget.addon, cancellation).catalog(
            catalog,
            extended: extended,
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
    final AddonMedia preview = AddonMedia({
      'id': id,
      'type': type,
      'name': id,
    }, expectedType: type);
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AddonTitlePage(
          addon: widget.addon,
          preview: preview,
          extended: false,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
                          decoration: InputDecoration(labelText: extra.key),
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
            if (_error case final String error) Text(error),
            if (_hasSearched && _results.isEmpty)
              Text(context.t('No results.')),
            for (final AddonMedia item in _results)
              ListTile(
                title: Text(item.title),
                subtitle: item.release.isEmpty ? null : Text(item.release),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => AddonTitlePage(
                      addon: widget.addon,
                      preview: item,
                      extended: extended,
                    ),
                  ),
                ),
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
    this.resumeOnOpen = false,
  });
  final NetworkAddon addon;
  final AddonMedia preview;
  final bool extended;
  final MediaItem? libraryManga;
  final bool resumeOnOpen;

  @override
  ConsumerState<AddonTitlePage> createState() => _AddonTitlePageState();
}

class _AddonTitlePageState extends ConsumerState<AddonTitlePage> {
  final AddonCancellation _cancellation = AddonCancellation();
  late final AddonLibrary _library = AddonLibrary(
    ref.read(addonProtocolProvider),
    widget.addon,
    _cancellation,
  );
  late final Future<AddonMedia> _media = _library.metadata(
    widget.preview,
    extended: widget.extended,
  );
  late final Future<List<AddonJson>> _chapters = _library
      .resource(
        'chapters',
        widget.preview.type,
        widget.preview.id,
        extended: true,
      )
      .then((response) => addonObjects(response['chapters']));
  bool _busy = false;
  bool _resumeOpened = false;

  late Future<List<String>?> _checkpoint = _readCheckpoint();

  String get _checkpointKey =>
      'network_addon_reader.${base64Url.encode(utf8.encode(jsonEncode([widget.addon.key, widget.preview.type, widget.preview.id])))}';

  Future<List<String>?> _readCheckpoint() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getStringList(_checkpointKey);
  }

  Future<void> _openChapter(
    AddonMedia media,
    String id,
    String label,
    int page, {
    int? trackerChapter,
  }) async {
    final canonical = widget.libraryManga;
    final bool matches =
        canonical != null &&
        MediaIdentity(
          establishedAddonIds(canonical),
          scope: 'library',
          id: canonical.id,
        ).matches(
          MediaIdentity(
            media.externalIds,
            scope: widget.addon.key,
            id: media.id,
          ),
        );
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => _AddonReader(
          addon: widget.addon,
          media: media,
          chapter: id,
          label: label,
          initialPage: page,
          onFinish: matches && trackerChapter != null
              ? () async {
                  try {
                    final saved = await ref
                        .read(trackerSyncCoordinatorProvider)
                        .markAddonChapterRead(canonical, trackerChapter);
                    if (mounted) {
                      _showError(
                        context,
                        saved
                            ? 'Chapter marked read.'
                            : 'Only the next chapter of an active tracker entry can be marked read here.',
                      );
                    }
                  } on Object {
                    if (mounted) {
                      _showError(context, 'Could not save tracker progress.');
                    }
                  }
                }
              : null,
          onPage: (int index) async {
            final preferences = await SharedPreferences.getInstance();
            await preferences.setStringList(_checkpointKey, [id, '$index']);
            await rememberAddonReading((
              addon: widget.addon.key,
              type: media.type,
              id: media.id,
              title: media.title,
            ));
            if (mounted) ref.invalidate(lastAddonReadingProvider);
          },
        ),
      ),
    );
    if (mounted) {
      setState(() {
        _checkpoint = _readCheckpoint();
      });
    }
  }

  @override
  void dispose() {
    _cancellation.cancel();
    super.dispose();
  }

  Future<void> _play(AddonMedia media, AddonEpisode episode) async {
    setState(() => _busy = true);
    final List<NetworkAddon> addons =
        ref.read(universalAddonsProvider).value ?? [widget.addon];
    try {
      final companion = await ref.read(addonTorrentCompanionProvider.future);
      var selectedEpisode = episode;
      var fullscreen = false;
      final List<AddonEpisode> episodes = AddonEpisode.fromMedia(media);
      while (mounted && !_cancellation.isCancelled) {
        final result = await AddonPlayback(
          _library.protocol,
          addons,
          _cancellation,
          torrentCompanion: companion,
        ).resolve(widget.addon, media, selectedEpisode);
        if (!mounted) return;
        if (result.item != null) {
          final Object? selection = await context.push(
            AppRoutes.watchPlay,
            extra: DirectPlayerRouteArgs(
              item: result.item!,
              startInFullscreen: fullscreen,
            ),
          );
          if (selection is PlayerEpisodeSelectionResult) {
            final List<AddonEpisode> matches = episodes
                .where((entry) => entry.selectionId == selection.episodeHref)
                .toList();
            if (matches.length != 1) break;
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
            if (current < 0 || current + 1 >= episodes.length) break;
            selectedEpisode = episodes[current + 1];
            fullscreen = selection.startInFullscreen;
            continue;
          }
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
      if (mounted) _showError(context, error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _downloadChapter(
    AddonMedia media,
    String id,
    String label,
    int ordinal,
  ) async {
    try {
      final added = await ref
          .read(downloadsProvider.notifier)
          .enqueueAddonChapter(
            addon: widget.addon,
            title: media,
            chapterId: id,
            chapterTitle: label,
            ordinal: ordinal,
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
  ).showSnackBar(SnackBar(content: Text(context.t(error))));

  @override
  Widget build(BuildContext context) {
    ref.watch(addonTorrentCompanionProvider);
    return Scaffold(
      appBar: AppBar(title: Text(widget.preview.title)),
      body: SafeArea(
        child: FutureBuilder<AddonMedia>(
          future: _media,
          builder: (BuildContext context, AsyncSnapshot<AddonMedia> snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text('${snapshot.error}'));
            }
            final AddonMedia? media = snapshot.data;
            if (media == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                if (media.description.isNotEmpty) Text(media.description),
                if (_busy) const LinearProgressIndicator(),
                if (widget.extended &&
                    widget.addon.capabilities?.versions['reader'] == 1 &&
                    const {'manga', 'manhwa', 'manhua'}.contains(media.type))
                  FutureBuilder<List<AddonJson>>(
                    future: _chapters,
                    builder:
                        (
                          BuildContext context,
                          AsyncSnapshot<List<AddonJson>> snapshot,
                        ) {
                          if (snapshot.hasError) {
                            return Text('${snapshot.error}');
                          }
                          if (!snapshot.hasData) {
                            return const LinearProgressIndicator();
                          }
                          return Column(
                            children: [
                              FutureBuilder<List<String>?>(
                                future: _checkpoint,
                                builder: (context, checkpoint) {
                                  final saved = checkpoint.data;
                                  if (saved == null || saved.length != 2) {
                                    return const SizedBox.shrink();
                                  }
                                  final int? page = int.tryParse(saved[1]);
                                  final matches = snapshot.data!.where(
                                    (chapter) =>
                                        chapter['id'] == saved[0] &&
                                        safeAddonRouteValue(saved[0]) &&
                                        _library.allows([
                                          media.rating,
                                          AddonContentPolicy.rating(
                                            chapter['classification'],
                                          ),
                                        ]),
                                  );
                                  if (page == null ||
                                      page < 0 ||
                                      matches.length != 1) {
                                    return const SizedBox.shrink();
                                  }
                                  if (widget.resumeOnOpen && !_resumeOpened) {
                                    _resumeOpened = true;
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (mounted) {
                                            _openChapter(
                                              media,
                                              saved[0],
                                              addonText(
                                                    matches.single['name'],
                                                  ) ??
                                                  saved[0],
                                              page,
                                            );
                                          }
                                        });
                                  }
                                  return ListTile(
                                    title: Text(context.t('Continue reading')),
                                    onTap: () => _openChapter(
                                      media,
                                      saved[0],
                                      addonText(matches.single['name']) ??
                                          saved[0],
                                      page,
                                      trackerChapter: _trackerChapter(
                                        matches.single,
                                        snapshot.data!,
                                      ),
                                    ),
                                  );
                                },
                              ),
                              for (final (ordinal, chapter)
                                  in snapshot.data!.indexed)
                                if (_library.allows([
                                  media.rating,
                                  AddonContentPolicy.rating(
                                    chapter['classification'],
                                  ),
                                ]))
                                  if (addonText(chapter['id'])
                                      case final String id
                                      when safeAddonRouteValue(id))
                                    ListTile(
                                      title: Text(
                                        addonText(chapter['name']) ?? id,
                                      ),
                                      trailing:
                                          !kIsWeb &&
                                              chapter['downloadAllowed'] !=
                                                  false &&
                                              downloadableAddonId(media.id) &&
                                              downloadableAddonId(id)
                                          ? IconButton(
                                              icon: const Icon(
                                                Icons.download_outlined,
                                              ),
                                              tooltip: context.t(
                                                'Download chapter',
                                              ),
                                              onPressed: () => _downloadChapter(
                                                media,
                                                id,
                                                addonText(chapter['name']) ??
                                                    id,
                                                ordinal + 1,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.menu_book_outlined,
                                            ),
                                      onTap: () => _openChapter(
                                        media,
                                        id,
                                        addonText(chapter['name']) ?? id,
                                        0,
                                        trackerChapter: _trackerChapter(
                                          chapter,
                                          snapshot.data!,
                                        ),
                                      ),
                                    ),
                            ],
                          );
                        },
                  )
                else
                  for (final AddonEpisode episode in AddonEpisode.fromMedia(
                    media,
                  ))
                    ListTile(
                      title: Text(episode.title),
                      subtitle: media.type == 'series'
                          ? Text('S${episode.season} · E${episode.number}')
                          : null,
                      trailing: const Icon(Icons.play_arrow_rounded),
                      onTap: _busy ? null : () => _play(media, episode),
                    ),
              ],
            );
          },
        ),
      ),
    );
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
    required this.addon,
    required this.media,
    required this.chapter,
    required this.label,
    required this.initialPage,
    required this.onPage,
    this.onFinish,
  });

  final NetworkAddon addon;
  final AddonMedia media;
  final String chapter;
  final String label;
  final int initialPage;
  final Future<void> Function(int) onPage;
  final Future<void> Function()? onFinish;

  @override
  ConsumerState<_AddonReader> createState() => _AddonReaderState();
}

class _AddonReaderState extends ConsumerState<_AddonReader> {
  final AddonCancellation _cancellation = AddonCancellation();
  late final AddonLibrary _library = AddonLibrary(
    ref.read(addonProtocolProvider),
    widget.addon,
    _cancellation,
  );
  late final Future<List<Uri>> _urls = addonChapterPages(
    _library,
    widget.media,
    widget.chapter,
  );

  @override
  void dispose() {
    _cancellation.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Uri>>(
    future: _urls,
    builder: (context, snapshot) {
      final urls = snapshot.data;
      if (urls == null) {
        return Scaffold(
          appBar: AppBar(title: Text(widget.label)),
          body: Center(
            child: snapshot.hasError
                ? Text(context.t('Could not open this chapter.'))
                : const CircularProgressIndicator(),
          ),
        );
      }
      return AddonPageReader(
        title: widget.label,
        count: urls.length,
        rtl: widget.media.direction == 'rtl',
        initialPage: widget.initialPage,
        read: (index) => _library.protocol.transport.image(
          urls[index],
          allowLocal: widget.addon.permitsLocal(urls[index]),
          cancellation: _cancellation,
        ),
        onPage: widget.onPage,
        onFinish: widget.onFinish,
      );
    },
  );
}
