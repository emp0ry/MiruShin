part of 'profile_page.dart';

/// Only the viewer has a history page. Its search stays on the device, and
/// changing its filters never changes the home screen widget's preferences.
class ProfileHistoryPage extends ConsumerStatefulWidget {
  const ProfileHistoryPage({this.initialCategory, super.key});
  final String? initialCategory;

  @override
  ConsumerState<ProfileHistoryPage> createState() => _ProfileHistoryPageState();
}

enum _HistoryFilter {
  all('All'),
  anime('Anime'),
  manga('Manga'),
  screen('Film & TV');

  const _HistoryFilter(this.label);
  final String label;

  bool accepts(MediaItem media) => switch (this) {
    all => true,
    anime => media.type == MediaType.anime && !media.isReading,
    manga => media.isReading,
    screen => media.type == MediaType.movie || media.type == MediaType.series,
  };

  static _HistoryFilter parse(String? raw) => values.asNameMap()[raw] ?? all;
}

class _ProfileHistoryPageState extends ConsumerState<ProfileHistoryPage> {
  final _search = TextEditingController();
  final _focus = FocusNode(debugLabel: 'History search');
  final _scroll = ScrollController();
  late _HistoryFilter _filter = _HistoryFilter.parse(widget.initialCategory);
  int _pages = 1;

  @override
  void didUpdateWidget(ProfileHistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialCategory != oldWidget.initialCategory) {
      _filter = _HistoryFilter.parse(widget.initialCategory);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _select(_HistoryFilter filter) {
    setState(() => _filter = filter);
    updatePageQuery(context, {
      'category': filter == _HistoryFilter.all ? null : filter.name,
    });
    _top();
  }

  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final locale = Localizations.localeOf(context);
    final provider = homeSnapshotProvider((
      mask: 1 << HomeKind.history.index,
      russian: locale.languageCode == 'ru',
    ));
    final snapshot = ref.watch(provider);
    final viewer = ref.watch(aniListSignedInProvider)
        ? ref.watch(aniListViewerIdProvider)
        : null;
    final remote = <AniListActivity>[];
    bool more = false, loading = snapshot.loadingLocal;
    bool error = snapshot.libraryError || snapshot.eventsError;
    AniListActivitiesQuery request(int page) => AniListActivitiesQuery(
      userId: viewer,
      typeIn: const ['ANIME_LIST', 'MANGA_LIST'],
      page: page,
    );
    if (viewer != null) {
      for (int page = 1; page <= _pages; page++) {
        final result = ref.watch(aniListActivitiesProvider(request(page)));
        more = false;
        if (result.hasError || result.isLoading) {
          loading |= result.isLoading;
          error |= result.hasError;
          break;
        }
        final chunk = result.requireValue;
        remote.addAll(chunk.items.where((a) => a.primaryUser.id == viewer));
        more = chunk.hasNextPage;
        if (!more) break;
      }
    }

    Future<void> refresh() async {
      ref.invalidate(widgetEventsProvider);
      ref.invalidate(provider);
      retryLocalLibrary(ref);
      if (viewer != null) {
        for (var page = 1; page <= _pages; page++) {
          ref.invalidate(aniListActivitiesProvider(request(page)));
        }
      }
      setState(() => _pages = 1);
    }

    final query = _search.text.trim().toLowerCase();
    final rows = snapshot.history(remote).where((row) {
      final media = row.media;
      return _filter.accepts(media) &&
          (query.isEmpty ||
              [
                media.title,
                media.originalTitle,
                ...media.aliases,
              ].any((text) => text.toLowerCase().contains(query)));
    }).toList();
    final today = DateUtils.dateOnly(snapshot.now.toLocal());
    String dayTitle(DateTime time) {
      final day = DateUtils.dateOnly(time);
      if (day == today) return context.t('Today');
      if (day == DateTime(today.year, today.month, today.day - 1)) {
        return context.t('Yesterday');
      }
      return (day.year == today.year
              ? DateFormat.MMMMEEEEd(locale.toString())
              : DateFormat.yMMMMd(locale.toString()))
          .format(day);
    }

    return AdaptivePage(
      maxWidth: 900,
      bottomPadding: 0,
      child: PageRefreshIndicator(
        onRefresh: refresh,
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _ProfileCollectionHeading(
                    title: 'History',
                    backRoute: AppRoutes.profile,
                    trailing: IconButton(
                      onPressed: refresh,
                      tooltip: context.t('Refresh'),
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  CatalogSearchField(
                    controller: _search,
                    focusNode: _focus,
                    onChanged: (_) {
                      setState(() {});
                      _top();
                    },
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Wrap(
                    spacing: AppSpacing.sm,
                    children: [
                      for (final filter in _HistoryFilter.values)
                        ChoiceChip(
                          label: Text(context.t(filter.label)),
                          labelStyle: Theme.of(context).textTheme.labelLarge,
                          labelPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          selected: _filter == filter,
                          showCheckmark: false,
                          onSelected: (_) => _select(filter),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            SliverList.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                final first =
                    index == 0 ||
                    !DateUtils.isSameDay(rows[index - 1].date, row.date);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (first)
                      Padding(
                        padding: const EdgeInsets.only(top: 22, bottom: 10),
                        child: Semantics(
                          header: true,
                          child: Text(
                            dayTitle(row.date),
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    _HistoryTile(row: row),
                  ],
                );
              },
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 42),
                child: Column(
                  children: [
                    if (loading)
                      const _ProfileProgress()
                    else if (error)
                      _ProfileRetry(
                        label: 'Could not load activity',
                        onRetry: refresh,
                      )
                    else if (rows.isEmpty)
                      if (query.isNotEmpty || _filter != _HistoryFilter.all)
                        Text(context.t('No results found.'))
                      else
                        const NeutralPlaceholder(
                          title: 'Nothing here yet',
                          message:
                              'Start watching or reading to see your history here.',
                          icon: Icons.history_rounded,
                        ),
                    if (more && !loading)
                      TextButton.icon(
                        onPressed: () => setState(() => _pages++),
                        icon: const Icon(Icons.expand_more_rounded),
                        label: Text(context.t('Load more')),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.row});
  final HistoryVisit row;

  @override
  Widget build(BuildContext context) {
    final item = row.media;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final icon = item.isReading
        ? Icons.auto_stories_rounded
        : Icons.play_circle_outline_rounded;
    final number = row.part == row.part.toInt() ? row.part.toInt() : row.part;
    final progress = [
      if (row.activity case final activity?)
        _activityStatus(context, activity)
      else ...[
        if (number > 0 && item.type != MediaType.movie)
          context.tf(item.isReading ? 'Chapter {n}' : 'Episode {n}', {
            'n': number,
          }),
        if (row.page case final page?) '${context.t('Page')} $page',
        if (row.completed) context.t('Completed'),
      ],
    ].join('  ·  ');
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHigh,
      child: Center(child: Icon(icon, color: colors.primary)),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: AppRadius.all(AppRadius.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () =>
              context.push(AppRoutes.mediaDetailsPath(item.id), extra: item),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: AppRadius.all(AppRadius.md),
                  child: SizedBox(
                    width: 63,
                    height: 88,
                    child: item.posterUrl.isEmpty
                        ? placeholder
                        : PosterImage(
                            imageUrl: item.posterUrl,
                            errorWidget: (_, _, _) => placeholder,
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${context.t(item.isReading ? 'Manga' : item.type.labelKey)}  ·  ${TimeOfDay.fromDateTime(row.date).format(context)}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.primary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (progress.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          progress,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (row.fraction case final fraction?
                          when fraction < 1) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value: fraction,
                          minHeight: 4,
                          borderRadius: AppRadius.all(4),
                        ),
                      ],
                    ],
                  ),
                ),
                if (row.resume)
                  IconButton.filledTonal(
                    tooltip: context.t(
                      item.isReading ? 'Continue reading' : 'Resume',
                    ),
                    onPressed: () => context.push(
                      AppRoutes.watchPath(item.id),
                      extra: ContinueRouteArgs(item),
                    ),
                    icon: Icon(
                      item.isReading
                          ? Icons.menu_book_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  )
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
