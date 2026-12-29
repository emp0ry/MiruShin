import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/network/catalog_request_context.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/media_poster_card.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/sheet_list.dart';

import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../catalog/application/catalog_library.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../profile/application/anilist_profile_provider.dart';
import '../../profile/presentation/widgets/anilist_rich_text.dart';
import '../../tracking/data/anilist_api_client.dart';
import '../../tracking/domain/anilist_connections.dart';
import '../../tracking/presentation/anilist_login_flow.dart';
import '../application/anilist_connections.dart';

void _openMedia(BuildContext context, MediaItem media) {
  context.push(AppRoutes.mediaDetailsPath(media.id), extra: media);
}

class ServiceButtons extends StatelessWidget {
  const ServiceButtons(this.links, {super.key});
  final List<ServiceLink> links;

  Future<void> _open(BuildContext context, ServiceLink link) async {
    try {
      if (await launchUrl(link.url, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // Desktop and web handlers may reject a URL by throwing.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.t('Could not open link'))));
    }
  }

  void _choose(BuildContext context, List<ServiceLink> choices) {
    if (choices.length == 1) {
      unawaited(_open(context, choices.first));
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: SheetList(
          header: ListTile(
            title: Text(
              choices.first.site,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(sheet).textTheme.titleLarge,
            ),
          ),
          children: [
            for (final link in choices)
              ListTile(
                title: Text(
                  [
                    if (link.language.isNotEmpty) sheet.t(link.language),
                    if (link.notes.isNotEmpty) link.notes,
                    if (link.language.isEmpty && link.notes.isEmpty)
                      link.url.host,
                  ].join(' · '),
                ),
                subtitle: Text(
                  link.url.toString(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_open(context, link));
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<ServiceLink>>{};
    for (final link in links) {
      (groups[link.site.toLowerCase()] ??= []).add(link);
    }
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final options in groups.values)
          ActionChip(
            avatar: _serviceIcon(context, options.first),
            visualDensity: VisualDensity.compact,
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    context.t(options.first.site),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (options.length > 1)
                  const Icon(Icons.expand_more_rounded, size: 18),
              ],
            ),
            onPressed: () => _choose(context, options),
          ),
      ],
    );
  }

  Widget _serviceIcon(BuildContext context, ServiceLink link) {
    final fallback = Icon(
      link.type == 'STREAMING'
          ? Icons.play_circle_outline_rounded
          : Icons.link_rounded,
      size: 17,
    );
    if (link.icon.isEmpty) return fallback;
    return Image.network(
      link.icon,
      width: 17,
      height: 17,
      fit: BoxFit.contain,
      color: Theme.of(context).colorScheme.primary,
      errorBuilder: (_, _, _) => fallback,
    );
  }
}

class EntityProfilePage extends ConsumerWidget {
  const EntityProfilePage({required this.entityKey, super.key});
  final EntityKey? entityKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = entityKey;
    final profile = key == null ? null : ref.watch(entityProfileProvider(key));
    return AdaptivePage(
      maxWidth: 1200,
      onRefresh: key == null
          ? null
          : () async {
              await ref
                  .refresh(entityProfileProvider(key).future)
                  .then<void>((_) {}, onError: (Object _, StackTrace _) {});
            },
      child: ListView(
        physics: AdaptivePage.refreshPhysics,
        children: [
          Row(
            children: [
              PageBackButton(
                onPressed: () => goBackOrGo(context, AppRoutes.discovery),
              ),
              Expanded(
                child: Text(
                  context.t(key?.kind.field ?? 'Profile'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (profile?.value case final data?) _EntityHeart(data),
            ],
          ),
          const SizedBox(height: 16),
          if (key == null)
            Text(context.t('No Results Yet'))
          else
            profile!.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => Center(
                child: TextButton.icon(
                  onPressed: () => ref.invalidate(entityProfileProvider(key)),
                  icon: const Icon(Icons.refresh),
                  label: Text(context.t('Retry')),
                ),
              ),
              data: (data) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ProfileHeader(data),
                  CreditsOverview(
                    id: key.id,
                    kind: key.kind,
                    sections: data.sections,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader(this.profile);
  final EntityProfile profile;
  @override
  Widget build(BuildContext context) {
    final entity = profile.entity;
    final studio = entity.key.kind == EntityKind.studio;
    final theme = Theme.of(context);
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: SizedBox(
                  width: studio ? 64 : 96,
                  height: studio ? 64 : 136,
                  child: studio
                      ? ColoredBox(
                          color: theme.colorScheme.primaryContainer,
                          child: Icon(
                            Icons.business_outlined,
                            size: 34,
                            color: theme.colorScheme.onPrimaryContainer,
                          ),
                        )
                      : _portrait(entity.image),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      entity.name,
                      style: theme.textTheme.headlineMedium,
                    ),
                    if (profile.facts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        profile.facts
                            .map(
                              (e) => e.split(' · ').map(context.t).join(' · '),
                            )
                            .join(' · '),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      '${context.t("Favourites")} · ${profile.count}',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (profile.description.isNotEmpty) ...[
            const SizedBox(height: 16),
            ExpandableAniListText(
              text: profile.description,
              maxLines: 5,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ],
        ],
      ),
    );
  }
}

class _EntityHeart extends ConsumerWidget {
  const _EntityHeart(this.profile);
  final EntityProfile profile;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = profile.entity.key;
    final busy =
        ref.watch(entityWritesProvider.select((set) => set.contains(key))) ||
        ref.watch(entityProfileProvider(key).select((p) => p.isLoading));
    final selected = profile.favourite == true;
    return IconButton(
      tooltip: context.t(
        selected ? 'Remove from favourites' : 'Add to favourites',
      ),
      icon: busy
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              selected ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: selected ? Theme.of(context).colorScheme.primary : null,
            ),
      onPressed: busy
          ? null
          : () async {
              if (!ref.read(aniListSignedInProvider)) {
                await loginAniList(context, ref);
                return;
              }
              try {
                await ref
                    .read(entityWritesProvider.notifier)
                    .setFavourite(key, !selected);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(context.t('Could not update favourites.')),
                    ),
                  );
                }
              }
            },
    );
  }
}

class CreditsOverview extends StatelessWidget {
  const CreditsOverview({
    required this.id,
    required this.sections,
    this.kind,
    this.manga = false,
    super.key,
  });
  final int id;
  final EntityKind? kind;
  final bool manga;
  final Map<CreditSection, CreditPage> sections;
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in sections.entries)
          if (entry.value.items.isNotEmpty || entry.value.more)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xl),
              child: _CreditShelf(
                key: ValueKey((id, kind, entry.key)),
                source: (id: id, kind: kind, manga: manga, section: entry.key),
                first: entry.value,
              ),
            ),
      ],
    );
  }
}

typedef _Source = ({
  int id,
  EntityKind? kind,
  bool manga,
  CreditSection section,
});

typedef _CreditSnapshot = ({CreditPage first, int page});

Widget creditsPage(GoRouterState state) {
  final params = state.pathParameters;
  final kind = EntityKind.values
      .where((k) => k.name == params['kind'])
      .firstOrNull;
  final section = CreditSection.values
      .where((s) => s.name == params['section'])
      .firstOrNull;
  final id = int.tryParse(params['id'] ?? '');
  if (id == null ||
      id <= 0 ||
      section == null ||
      (kind == null && params['kind'] != 'media')) {
    return const EntityProfilePage(entityKey: null);
  }
  final snapshot = state.extra is _CreditSnapshot
      ? state.extra! as _CreditSnapshot
      : null;
  return AdaptivePage(
    maxWidth: 1200,
    child: _CreditShelf(
      source: (
        id: id,
        kind: kind,
        manga: state.uri.queryParameters['type'] == 'manga',
        section: section,
      ),
      first: snapshot?.first ?? const CreditPage([], more: true),
      startPage: snapshot?.page ?? 0,
      full: true,
    ),
  );
}

class _CreditShelf extends ConsumerStatefulWidget {
  const _CreditShelf({
    required this.source,
    required this.first,
    this.full = false,
    this.startPage = 1,
    super.key,
  });
  final _Source source;
  final CreditPage first;
  final bool full;
  final int startPage;
  @override
  ConsumerState<_CreditShelf> createState() => _CreditShelfState();
}

class _CreditShelfState extends ConsumerState<_CreditShelf> {
  late List<Credit> items;
  int page = 1;
  bool loading = false, failed = false, more = false;
  int generation = 0;
  final scroll = ScrollController();
  CatalogRequestContext? pending;

  CreditSection get section => widget.source.section;
  bool get recommendations => section == CreditSection.recommendations;

  @override
  void initState() {
    super.initState();
    _reset();
    scroll.addListener(_nearEnd);
  }

  @override
  void didUpdateWidget(_CreditShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A full list owns its loaded pages. History restoration can discard
    // the optional first batch without changing the source.
    if (widget.source != oldWidget.source ||
        (!widget.full && widget.first != oldWidget.first)) {
      _reset();
    }
  }

  void _reset() {
    pending?.cancel();
    generation++;
    items = [...widget.first.items];
    more = widget.first.more;
    page = widget.startPage;
    loading = failed = false;
    _fillViewport();
  }

  // The first six cards may fit entirely on desktop. There is no scroll
  // notification in that case. Stop when a page adds nothing.
  void _fillViewport() {
    if (!more) return;
    final version = generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || version != generation || failed) return;
      if (items.isEmpty ||
          (scroll.hasClients && scroll.position.maxScrollExtent <= 0)) {
        unawaited(_load());
      }
    });
  }

  @override
  void dispose() {
    pending?.cancel();
    scroll.dispose();
    super.dispose();
  }

  void _nearEnd() {
    if (scroll.hasClients && scroll.position.extentAfter < 380 && !failed) {
      _load();
    }
  }

  Future<void> _load() async {
    if (loading || !more) return;
    final version = generation;
    final source = widget.source;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final client = ref.read(anilistApiClientProvider);
      final request = pending = CatalogRequestContext();
      final next = await request.run(
        () => client.creditPage(
          id: source.id,
          kind: source.kind,
          section: section,
          manga: source.manga,
          page: page + 1,
        ),
      );
      if (!mounted || version != generation) return;
      final previousCount = items.length;
      final seen = items.map((e) => e.key).toSet();
      setState(() {
        items.addAll(next.items.where((e) => seen.add(e.key)));
        more = next.more;
        page++;
        loading = false;
      });
      if (items.length > previousCount) _fillViewport();
    } catch (_) {
      if (mounted && version == generation) {
        setState(() {
          loading = false;
          failed = true;
        });
      }
    }
  }

  void _viewAll() {
    final source = widget.source;
    final first = CreditPage(List.of(items), more: more);
    final startPage = page;
    if (GoRouter.maybeOf(context) != null) {
      final kind = source.kind?.name ?? 'media';
      final path = '/anilist/$kind/${source.id}/credits/${section.name}';
      context.push(
        source.manga ? '$path?type=manga' : path,
        extra: (first: first, page: startPage),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          body: SafeArea(
            child: AdaptivePage(
              maxWidth: 1200,
              child: _CreditShelf(
                source: source,
                first: first,
                full: true,
                startPage: startPage,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = context.t(section.label);
    final cast = section == CreditSection.characters && !widget.source.manga;
    const limit = 6;
    final language = cast ? ref.watch(voiceLanguageProvider) : '';
    final languages = <String>{
      for (final item in items)
        for (final voice in item.voices)
          if (voice.actor.language.isNotEmpty) voice.actor.language,
    };
    final actions = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (cast && languages.isNotEmpty)
          PopupMenuButton<String>(
            tooltip: context.t('Voice language'),
            onSelected: (lang) =>
                ref.read(voiceLanguageProvider.notifier).select(lang),
            itemBuilder: (context) => [
              for (final lang in {language, ...languages})
                CheckedPopupMenuItem(
                  value: lang,
                  checked: lang == language,
                  child: Text(context.t(lang)),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      context.t(language),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down_rounded, size: 20),
                ],
              ),
            ),
          ),
        if (!widget.full && (items.length > limit || more))
          TextButton(onPressed: _viewAll, child: Text(context.t('View all'))),
      ],
    );
    final heading = Text(
      title,
      style: Theme.of(context).textTheme.headlineMedium,
    );
    final header = LayoutBuilder(
      builder: (context, box) {
        final small =
            cast &&
            languages.isNotEmpty &&
            (box.maxWidth < 440 ||
                MediaQuery.textScalerOf(context).scale(14) > 18);
        final row = Row(
          children: [
            if (widget.full)
              PageBackButton(
                onPressed: () {
                  final router = GoRouter.maybeOf(context);
                  goBackOrGo(
                    context,
                    router == null
                        ? AppRoutes.discovery
                        : AppRoutes.parentOf(router.state.uri),
                  );
                },
              ),
            Expanded(child: heading),
            if (!small) actions,
          ],
        );
        if (!small) return row;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [row, actions],
        );
      },
    );
    final footer = loading
        ? const Center(
            child: SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : TextButton.icon(
            onPressed: _load,
            icon: Icon(failed ? Icons.refresh : Icons.add),
            label: Text(context.t(failed ? 'Retry' : 'Show more')),
          );
    if (widget.full) {
      return LayoutBuilder(
        builder: (context, box) {
          final columns = recommendations
              ? MediaPosterCard.gridDelegateFor(
                  context,
                  box.maxWidth,
                ).crossAxisCount
              : _columns(context, box.maxWidth);
          final rows = (items.length / columns).ceil();
          return ListView.builder(
            controller: scroll,
            itemCount: rows + 1 + (more ? 1 : 0),
            itemBuilder: (context, i) {
              if (i == 0) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: header,
                );
              }
              if (i > rows) return footer;
              return _row(columns, i - 1, language, items.length);
            },
          );
        },
      );
    }
    if (items.isEmpty && !more) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        const SizedBox(height: 8),
        if (items.isEmpty)
          footer
        else if (recommendations)
          SizedBox(
            height: MediaPosterCard.extentFor(context, 128),
            child: ListView.separated(
              controller: scroll,
              scrollDirection: Axis.horizontal,
              itemCount: items.length + (more ? 1 : 0),
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                if (i == items.length) return Center(child: footer);
                return SizedBox(
                  width: 128,
                  child: _RecommendationPoster(items[i].media!),
                );
              },
            ),
          )
        else
          LayoutBuilder(
            builder: (context, box) {
              final columns = _columns(context, box.maxWidth);
              final count = items.length.clamp(0, limit);
              return Column(
                children: [
                  for (int row = 0; row * columns < count; row++)
                    _row(columns, row, language, count),
                ],
              );
            },
          ),
      ],
    );
  }

  int _columns(BuildContext context, double width) =>
      width >= 760 && MediaQuery.textScalerOf(context).scale(14) < 20 ? 2 : 1;
  Widget _row(int columns, int row, String language, int count) {
    Widget tile(int index) {
      if (index >= count) return const SizedBox.shrink();
      final item = items[index];
      if (recommendations) {
        return _RecommendationPoster(item.media!, showDetails: true);
      }
      return _CreditCard(item, language: language);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          for (int i = 0; i < columns; i++) ...[
            if (i > 0) const SizedBox(width: 12),
            Expanded(child: tile(row * columns + i)),
          ],
        ],
      ),
    );
  }
}

String _mediaFacts(BuildContext context, MediaItem media) {
  final status = humanReadableMediaStatus(media.statusLabel);
  return [
    context.t(
      mediaFormatLabel(
        media.externalIds['anilist_format'] ??
            (isAniListManga(media) ? 'Manga' : 'Anime'),
      ),
    ),
    if (status.isNotEmpty) context.t(status),
  ].join(' · ');
}

class _RecommendationPoster extends ConsumerWidget {
  const _RecommendationPoster(this.media, {this.showDetails = false});

  final MediaItem media;
  final bool showDetails;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = isAniListManga(media)
        ? CatalogLibraryScope.manga
        : CatalogLibraryScope.anime;
    final status = ref.watch(
      catalogLibraryProvider(
        scope,
      ).select((library) => library.lookup(media).status),
    );
    final poster = MediaPosterCard(
      item: media,
      statusBadgeLabel: status == null ? null : context.t(status),
      ratingStarColor: AppColors.warning,
      onTap: () => _openMedia(context, media),
    );
    if (!showDetails) return poster;

    return LayoutBuilder(
      builder: (context, box) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: MediaPosterCard.extentFor(context, box.maxWidth),
            child: poster,
          ),
          Text(
            _mediaFacts(context, media),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

Widget _portrait(String url) {
  if (url.isEmpty) {
    return const ColoredBox(
      color: Color(0x15000000),
      child: Icon(Icons.person_outline_rounded),
    );
  }
  return PosterImage(imageUrl: url);
}

class _CreditCard extends ConsumerWidget {
  const _CreditCard(this.entry, {required this.language});
  final Credit entry;
  final String language;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = entry.media;
    final person = entry.person;
    final voices = entry.voices
        .where((v) => v.actor.language == language)
        .toList();
    final actor = voices.firstOrNull;
    final parts = <Widget>[];
    if (person != null) {
      parts.add(
        _side(
          context,
          person.image,
          person.name,
          context.t(entry.role),
          () => context.push(AppRoutes.entityPath(person.key)),
        ),
      );
    }
    if (actor != null) {
      parts.add(
        _side(
          context,
          actor.actor.image,
          actor.actor.name,
          [
            context.t(language),
            if (actor.notes.isNotEmpty) context.t(actor.notes),
          ].join(' · '),
          () => context.push(AppRoutes.entityPath(actor.actor.key)),
          right: true,
        ),
      );
    }
    if (media != null) {
      final facts = [
        if (person == null && entry.role.isNotEmpty) context.t(entry.role),
        if (person == null) _mediaFacts(context, media),
      ];
      parts.add(
        _side(
          context,
          media.posterUrl,
          localizedCatalogTitle(ref, media),
          facts.join(' · '),
          () => _openMedia(context, media),
          right: person != null,
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: GlassCard(
        padding: EdgeInsets.zero,
        child: Material(
          color: Colors.transparent,
          child: LayoutBuilder(
            builder: (context, box) {
              final stacked =
                  parts.length == 2 &&
                  (box.maxWidth < 322 ||
                      MediaQuery.textScalerOf(context).scale(14) > 19);
              return Column(
                children: [
                  if (stacked)
                    ...parts
                  else
                    Row(
                      children: [
                        for (final part in parts) Expanded(child: part),
                      ],
                    ),
                  if (voices.length > 1)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        icon: const Icon(
                          Icons.record_voice_over_outlined,
                          size: 16,
                        ),
                        onPressed: () => showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          showDragHandle: true,
                          useSafeArea: true,
                          builder: (sheet) => SafeArea(
                            child: ListView(
                              shrinkWrap: true,
                              children: [
                                for (final voice in voices)
                                  ListTile(
                                    leading: SizedBox(
                                      width: 38,
                                      height: 52,
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: _portrait(voice.actor.image),
                                      ),
                                    ),
                                    title: Text(voice.actor.name),
                                    subtitle: Text(
                                      [
                                        context.t(language),
                                        if (voice.notes.isNotEmpty)
                                          context.t(voice.notes),
                                      ].join(' · '),
                                    ),
                                    onTap: () {
                                      Navigator.pop(sheet);
                                      context.push(
                                        AppRoutes.entityPath(voice.actor.key),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ),
                        label: Text(
                          '+${voices.length - 1} · ${context.t("Voice actors")}',
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _side(
    BuildContext context,
    String image,
    String name,
    String role,
    VoidCallback open, {
    bool right = false,
  }) {
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final height = (100 * scale).clamp(100.0, 170.0);
    final picture = SizedBox(
      height: height,
      width: 66,
      child: _portrait(image),
    );
    return InkWell(
      onTap: open,
      child: Row(
        children: [
          if (!right) picture,
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
              child: Column(
                crossAxisAlignment: right
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: right ? TextAlign.end : TextAlign.start,
                    style: theme.textTheme.titleSmall,
                  ),
                  if (role.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      role,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: right ? TextAlign.end : TextAlign.start,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (right) picture,
        ],
      ),
    );
  }
}
