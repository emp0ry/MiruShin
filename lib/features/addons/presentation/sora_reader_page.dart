import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/content/content_safety_policy.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../settings/application/content_safety_preferences.dart';
import '../application/addon_capabilities.dart';
import '../application/legacy_addon_access.dart';
import '../application/sora_addons_provider.dart';
import '../data/addon_transport.dart';
import '../data/sora_reader_image.dart';
import '../domain/sora_models.dart';
import '../domain/sora_reader.dart';
import '../protocol/addon_protocol.dart';
import 'addon_page_reader.dart';
import 'sora_message.dart';

bool canBrowseSoraReader(
  SoraInstalledAddon addon,
  ContentSafetyPolicy content,
) =>
    addon.enabled &&
    legacyReadingTypes(addon.manifest).isNotEmpty &&
    readerAllows(AddonContentPolicy.fromPolicy(content), addon.manifest.raw);

// Every pushed route has its own permission check, including a visible page
// while the module is updated, disabled, or removed in another screen.
class _Source {
  const _Source(this.addon, this.item);
  final SoraInstalledAddon addon;
  final MediaItem? item;

  Future<void> open(
    BuildContext context,
    Widget child, {
    Map? result,
    AddonRating? chapter,
  }) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final content = ref.watch(metadataContentPolicyProvider);
          final policy = AddonContentPolicy.fromPolicy(content);
          final installed = ref.watch(soraAddonsProvider).byId(addon.id);
          final consent = ref.watch(legacyAddonAccessProvider).value;
          if (ref.watch(contentSafetyPreferencesProvider).isLoading ||
              installed == null ||
              installed.updatedAt != addon.updatedAt ||
              consent?.allows(addon.id) != true ||
              !canBrowseSoraReader(installed, content) ||
              (item != null && !content.allowsInstalledAddonSources(item!)) ||
              (result != null && !readerAllows(policy, result)) ||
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

Future<void> openSoraReader(
  BuildContext context,
  SoraInstalledAddon addon, {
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
              error is SoraAddonException
                  ? soraMessage(context, error.message)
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
  late final query = TextEditingController(text: widget.source.item?.title);
  late Future<List<SoraSearchResult>>? results = query.text.isEmpty
      ? null
      : search();

  Future<List<SoraSearchResult>> search() {
    final addon = widget.source.addon;
    final keyword = query.text.trim();
    return ref
        .read(soraJsRuntimeProvider)
        .searchResults(
          addon: addon,
          keyword: keyword,
          languageCode: addon.manifest.language,
          titleVariants: [
            SoraTitleVariant(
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
    return Scaffold(
      appBar: AppBar(title: Text(source.addon.manifest.sourceName)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 850),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: TextField(
                    controller: query,
                    autofocus: source.item == null,
                    maxLength: 160,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                      hintText: context.t('Search'),
                      counterText: '',
                      suffixIcon: IconButton(
                        onPressed: submit,
                        tooltip: context.t('Search'),
                        icon: const Icon(Icons.search),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: FutureBuilder<List<SoraSearchResult>>(
                    future: results,
                    builder: (context, snapshot) {
                      if (results == null) return const SizedBox.shrink();
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return _error(context, snapshot.error, submit);
                      }
                      final items = snapshot.requireData
                          .where(
                            (r) =>
                                r.href.length <= 4096 &&
                                r.title.length <= 300 &&
                                readerAllows(policy, r.raw),
                          )
                          .take(100)
                          .toList();
                      if (items.isEmpty) {
                        return Center(
                          child: Text(context.t('No results found.')),
                        );
                      }
                      return ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (context, index) {
                          final match = items[index];
                          final subtitle = match.raw['subtitle'];
                          return ListTile(
                            leading: const Icon(Icons.menu_book_outlined),
                            title: Text(
                              match.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle:
                                subtitle is String && subtitle.length <= 160
                                ? Text(subtitle)
                                : null,
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => source.open(
                              context,
                              _Chapters(source, match),
                              result: match.raw,
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

class _Chapters extends ConsumerStatefulWidget {
  const _Chapters(this.source, this.match);
  final _Source source;
  final SoraSearchResult match;
  @override
  ConsumerState<_Chapters> createState() => _ChaptersState();
}

typedef _Loaded = ({Object? chapters, SharedPreferences prefs});

class _ChaptersState extends ConsumerState<_Chapters> {
  late Future<_Loaded> data = load();
  late final key =
      'sora.reader.v1.${_digest(jsonEncode([widget.source.addon.id, widget.match.href]))}';
  Future<_Loaded> load() async {
    final value = await ref
        .read(soraJsRuntimeProvider)
        .readResource(widget.source.addon, widget.match.href, pages: false);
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
    return Scaffold(
      appBar: AppBar(title: Text(widget.match.title)),
      body: SafeArea(
        child: FutureBuilder<_Loaded>(
          future: data,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return _error(context, snapshot.error, retry);
            }
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final value = snapshot.requireData;
            final List<SoraChapter> chapters;
            try {
              chapters = soraChapters(value.chapters, policy);
            } on SoraAddonException catch (e) {
              return _error(context, e, retry);
            }
            if (chapters.isEmpty) {
              return Center(child: Text(context.t('No chapters available.')));
            }
            final saved = value.prefs.getStringList(key);
            final last = saved?.length == 2
                ? chapters.indexWhere((c) => _digest(c.href) == saved!.first)
                : -1;
            Future<void> open(int index) async {
              final source = widget.source;
              final selected = chapters[index];
              final resume = index == last ? int.tryParse(saved!.last) ?? 0 : 0;
              await source.open(
                context,
                _Read(
                  source,
                  widget.match,
                  chapters,
                  index,
                  resume,
                  key,
                  value.prefs,
                ),
                result: widget.match.raw,
                chapter: selected.rating,
              );
              if (mounted) setState(() {});
            }

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 850),
                child: Column(
                  children: [
                    if (last >= 0)
                      ListTile(
                        title: Text(context.t('Continue reading')),
                        subtitle: Text(
                          chapters[last].label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        leading: Icon(
                          Icons.bookmark,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        onTap: () => open(last),
                      ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: chapters.length,
                        itemBuilder: (context, i) => ListTile(
                          selected: i == last,
                          title: Text(chapters[i].label),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => open(i),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Read extends ConsumerStatefulWidget {
  const _Read(
    this.source,
    this.match,
    this.chapters,
    this.start,
    this.page,
    this.prefKey,
    this.prefs,
  );
  final _Source source;
  final SoraSearchResult match;
  final List<SoraChapter> chapters;
  final int start, page;
  final String prefKey;
  final SharedPreferences prefs;
  @override
  ConsumerState<_Read> createState() => _ReadState();
}

class _ReadState extends ConsumerState<_Read> {
  late int index = widget.start;
  late int initialPage = widget.page;
  late Future<Object?> raw = load();
  AddonCancellation cancel = AddonCancellation();
  Future<Object?> load() => ref
      .read(soraJsRuntimeProvider)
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
      raw = load();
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
    final chapter = widget.chapters[index];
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
        final SoraReading data;
        try {
          data = soraReading(snapshot.data, addon.manifest, policy);
        } on Object catch (e) {
          return Scaffold(
            appBar: AppBar(),
            body: _error(context, e, () => go(index)),
          );
        }
        final text = data.paragraphs.isNotEmpty;
        final pages = text ? _textPages(data.paragraphs) : const <String>[];
        final token = cancel;
        return AddonPageReader(
          key: ObjectKey(token),
          title: chapter.label,
          rtl:
              !text &&
              (widget.match.raw['readingDirection'] ??
                      addon.manifest.raw['readingDirection']) ==
                  'rtl',
          initialPage: initialPage,
          asText: text,
          count: text ? pages.length : data.images.length,
          read: (page) async => text
              ? Uint8List.fromList(utf8.encode(pages[page]))
              : soraReaderImage(data.images[page], token),
          onPage: (page) async {
            if (token.isCancelled) return;
            await widget.prefs.setStringList(widget.prefKey, [
              _digest(chapter.href),
              page.toString(),
            ]);
          },
          previousChapter: index > 0 ? () => go(index - 1) : null,
          nextChapter: index + 1 < widget.chapters.length
              ? () => go(index + 1)
              : null,
        );
      },
    );
  }
}

// Paragraph boundaries stay stable across font and viewport changes.
List<String> _textPages(List<String> paragraphs) {
  final pages = <String>[];
  final section = StringBuffer();
  for (final paragraph in paragraphs) {
    if (section.isNotEmpty && section.length + paragraph.length > 1600) {
      pages.add(section.toString());
      section.clear();
    }
    if (section.isNotEmpty) section.write('\n\n');
    section.write(paragraph);
  }
  if (section.isNotEmpty) pages.add(section.toString());
  return pages;
}
