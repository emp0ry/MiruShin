part of 'profile_page.dart';

const double _activityActionExtent = 36;

class ProfileActivitiesPage extends ConsumerWidget {
  const ProfileActivitiesPage({this.userId, this.initialCategory, super.key});

  final int? userId;
  final String? initialCategory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewerId = ref.watch(aniListViewerIdProvider);
    if (viewerId == null) {
      return _SignedOutProfilePage(title: 'Activities', userId: userId);
    }
    final target = userId ?? viewerId;
    return _ActivitiesTimeline(
      key: ValueKey((target, viewerId)),
      userId: target,
      own: target == viewerId,
      initialCategory:
          _ActivityCategory.values
              .where((category) => category.name == initialCategory)
              .firstOrNull ??
          _ActivityCategory.all,
    );
  }
}

enum _ActivityCategory {
  all('All'),
  anime('Anime', 'ANIME_LIST'),
  manga('Manga', 'MANGA_LIST'),
  posts('Posts', 'TEXT'),
  messages('Messages', 'MESSAGE');

  const _ActivityCategory(this.label, [this.type]);

  final String label;
  final String? type;

  List<String> get types => type == null
      ? [
          for (final category in _ActivityCategory.values.skip(1))
            category.type!,
        ]
      : [type!];
}

class _ActivitiesTimeline extends ConsumerStatefulWidget {
  const _ActivitiesTimeline({
    required this.userId,
    required this.own,
    required this.initialCategory,
    super.key,
  });

  final int userId;
  final bool own;
  final _ActivityCategory initialCategory;

  @override
  ConsumerState<_ActivitiesTimeline> createState() =>
      _ActivitiesTimelineState();
}

class _ActivitiesTimelineState extends ConsumerState<_ActivitiesTimeline> {
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Activity search');
  final _items = <int, AniListActivity>{};
  late _ActivityCategory _category = widget.initialCategory;
  bool _loading = true;
  bool _hasMore = true;
  Object? _error;
  int _page = 0;
  int _loadVersion = 0;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load(reset: true));
    });
  }

  @override
  void didUpdateWidget(_ActivitiesTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialCategory != widget.initialCategory) {
      _selectCategory(widget.initialCategory);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    if (!mounted || (!reset && (_loading || !_hasMore))) return;
    final version = ++_loadVersion;
    final page = reset ? 1 : _page + 1;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _items.clear();
        _page = 0;
        _hasMore = true;
      }
    });
    try {
      final chunk = await ref
          .read(aniListProfileClientProvider)
          .fetchActivities(
            userId: widget.userId,
            typeIn: _category.types,
            page: page,
          );
      if (!mounted || version != _loadVersion) return;
      setState(() {
        for (final item in chunk.items) {
          _items.putIfAbsent(item.id, () => item);
        }
        _page = page;
        _hasMore = chunk.hasNextPage;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  void _selectCategory(_ActivityCategory category) {
    if (category == _category) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _category = category);
    unawaited(_load(reset: true));
  }

  void _updateActivity(AniListActivity item) {
    if (mounted && _items.containsKey(item.id)) {
      setState(() => _items[item.id] = item);
      _refreshProfileActivity();
    }
  }

  Future<void> _compose() async {
    if (await _showStatusComposer(context, ref) && mounted) {
      _refreshProfileActivity();
      await _load(reset: true);
    }
  }

  void _refreshProfileActivity() {
    ref.invalidate(
      aniListActivitiesProvider(
        AniListActivitiesQuery.profilePreview(widget.userId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final terms = _query.toLowerCase().trim().split(RegExp(r'\s+'));
    final searching = terms.first.isNotEmpty;
    final client = ref.watch(aniListProfileClientProvider);
    final results = [
      for (final item in _items.values)
        if (client.allowsActivity(item) &&
            (!searching || _matchesActivity(context, item, terms)))
          item,
    ];
    return AdaptivePage(
      maxWidth: 1080,
      bottomPadding: 0,
      child: PageRefreshIndicator(
        onRefresh: () => _load(reset: true),
        child: CustomScrollView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              sliver: SliverToBoxAdapter(
                child: _ActivityToolbar(
                  category: _category,
                  onCategory: (category) {
                    _selectCategory(category);
                    updatePageQuery(context, {
                      'category': category == _ActivityCategory.all
                          ? null
                          : category.name,
                    });
                  },
                  onCompose: widget.own ? _compose : null,
                  backTo: widget.own
                      ? AppRoutes.profile
                      : AppRoutes.profileUserPath(widget.userId),
                  search: CatalogSearchField(
                    controller: _search,
                    focusNode: _searchFocus,
                    compact: true,
                    hintText: 'Search activities',
                    onChanged: (value) => setState(() => _query = value),
                  ),
                ),
              ),
            ),
            if (results.isNotEmpty)
              SliverList.builder(
                itemCount: results.length,
                findChildIndexCallback: (key) {
                  if (key is! ValueKey<int>) return null;
                  final index = results.indexWhere(
                    (item) => item.id == key.value,
                  );
                  return index == -1 ? null : index;
                },
                itemBuilder: (context, index) {
                  final item = results[index];
                  return Padding(
                    key: ValueKey(item.id),
                    padding: const EdgeInsets.only(bottom: AppSpacing.md),
                    child: _ActivityTile(
                      item: item,
                      onChanged: _updateActivity,
                    ),
                  );
                },
              )
            else if (!_loading && _error == null)
              SliverToBoxAdapter(
                child: NeutralPlaceholder(
                  icon: searching
                      ? Icons.search_rounded
                      : Icons.history_rounded,
                  title: searching
                      ? 'No matching activities'
                      : 'Nothing here yet',
                  message: searching
                      ? _hasMore
                            ? 'Load older activities to keep searching.'
                            : 'Try a different search or category.'
                      : 'AniList activity will appear here once something is posted or tracked.',
                  height: 180,
                ),
              ),
            if (_loading || _error != null || (_hasMore && _page > 0))
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.lg),
                  child: Center(
                    child: _loading
                        ? const Padding(
                            padding: EdgeInsets.all(AppSpacing.md),
                            child: SizedBox.square(
                              dimension: 24,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : _error != null
                        ? Column(
                            children: [
                              _ErrorPlaceholder(message: _error.toString()),
                              TextButton(
                                onPressed: () => _load(reset: _page == 0),
                                child: Text(context.t('Retry')),
                              ),
                            ],
                          )
                        : OutlinedButton(
                            onPressed: _load,
                            child: Text(
                              context.t(
                                searching
                                    ? 'Search older activities'
                                    : 'Load more',
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
          ],
        ),
      ),
    );
  }
}

bool _matchesActivity(
  BuildContext context,
  AniListActivity item,
  List<String> terms,
) {
  final media = item.media;
  final text = [
    item.primaryUser.name,
    item.secondaryUser?.name ?? '',
    item.text,
    _activityStatus(context, item),
    item.statusLabel ?? '',
    if (media != null) ...[media.title, media.originalTitle, ...media.aliases],
  ].join(' ').toLowerCase();
  return terms.every(text.contains);
}

class _ActivityToolbar extends StatelessWidget {
  const _ActivityToolbar({
    required this.category,
    required this.onCategory,
    required this.onCompose,
    required this.search,
    required this.backTo,
  });

  final _ActivityCategory category;
  final ValueChanged<_ActivityCategory> onCategory;
  final VoidCallback? onCompose;
  final Widget search;
  final String backTo;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final theme = Theme.of(context);
        final compact =
            constraints.maxWidth < 620 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        final filterHeight = CatalogSearchField.compactHeightOf(context);
        final composeLabel = context.t('New Post');
        final categories = compact
            ? ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .42,
                ),
                child: PopupMenuButton<_ActivityCategory>(
                  tooltip: context.t('Filter activities'),
                  initialValue: category,
                  onSelected: onCategory,
                  itemBuilder: (context) => [
                    for (final option in _ActivityCategory.values)
                      CheckedPopupMenuItem(
                        value: option,
                        checked: option == category,
                        child: Text(context.t(option.label)),
                      ),
                  ],
                  child: Ink(
                    decoration: BoxDecoration(
                      borderRadius: AppRadius.all(AppRadius.sm),
                      color: category == _ActivityCategory.all
                          ? theme.colorScheme.surfaceContainerHigh
                          : theme.colorScheme.secondaryContainer,
                    ),
                    child: Container(
                      constraints: BoxConstraints(minHeight: filterHeight),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              context.t(category.label),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge?.copyWith(
                                letterSpacing: 0,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          const Icon(Icons.expand_more_rounded, size: 16),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            : Wrap(
                spacing: 6,
                runSpacing: AppSpacing.xs,
                children: [
                  for (final option in _ActivityCategory.values)
                    ChoiceChip(
                      label: Text(context.t(option.label)),
                      selected: option == category,
                      showCheckmark: false,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                      labelPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                        vertical: 2,
                      ),
                      visualDensity: VisualDensity.standard,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onSelected: (_) => onCategory(option),
                    ),
                ],
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                PageBackButton(
                  compact: true,
                  onPressed: () => goBackOrGo(context, backTo),
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: PageHeading(context.t('Activities'), compact: compact),
                ),
                if (onCompose != null) const SizedBox(width: AppSpacing.sm),
                if (onCompose != null && compact)
                  IconButton.filledTonal(
                    tooltip: composeLabel,
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(36),
                      visualDensity: VisualDensity.standard,
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onCompose,
                    iconSize: 17,
                    icon: const Icon(Icons.edit_outlined),
                  )
                else if (onCompose != null)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      visualDensity: VisualDensity.standard,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onCompose,
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: Text(composeLabel),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                if (compact) categories else Expanded(child: categories),
                const SizedBox(width: AppSpacing.sm),
                if (compact)
                  Expanded(child: search)
                else
                  SizedBox(
                    width: (constraints.maxWidth * .29).clamp(205.0, 300.0),
                    child: search,
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _ActivityTile extends ConsumerStatefulWidget {
  const _ActivityTile({required this.item, this.query, this.onChanged});

  final AniListActivity item;
  final AniListActivitiesQuery? query;
  final ValueChanged<AniListActivity>? onChanged;

  @override
  ConsumerState<_ActivityTile> createState() => _ActivityTileState();
}

class _ActivityTileState extends ConsumerState<_ActivityTile> {
  AniListActivity? _updated;
  AniListMarkup? _parsedMarkup;
  bool _busy = false;

  @override
  void didUpdateWidget(covariant _ActivityTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item != widget.item) _updated = null;
    if (oldWidget.item.markup != widget.item.markup) _parsedMarkup = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _parsedMarkup = null;
  }

  @override
  Widget build(BuildContext context) {
    final item = _updated ?? widget.item;
    if (!ref.watch(aniListProfileClientProvider).allowsActivity(item)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final status = _activityStatus(context, item);
    final policy = ref.watch(metadataContentPolicyProvider);
    final media = item.media == null ? null : policy.forDisplay(item.media!);
    final body = item.text.isEmpty ? status : item.text;
    final actions = _ActivityActions(
      item: item,
      busy: _busy,
      onLike: () => _runMutation(
        (client) => client.toggleActivityLike(item.id),
        item.copyWith(
          isLiked: !item.isLiked,
          likeCount: math.max(0, item.likeCount + (item.isLiked ? -1 : 1)),
        ),
      ),
      onSubscription: () => _runMutation(
        (client) => client.toggleActivitySubscription(
          id: item.id,
          subscribe: !item.isSubscribed,
        ),
        item.copyWith(isSubscribed: !item.isSubscribed),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ActivityHeader(item: item),
        const SizedBox(height: AppSpacing.xs),
        Material(
          key: const ValueKey('activity-content'),
          color: item.type == 'MESSAGE'
              ? Color.lerp(
                  theme.colorScheme.surfaceContainer,
                  theme.colorScheme.surfaceContainerHigh,
                  .28,
                )
              : theme.colorScheme.surfaceContainer,
          borderRadius: AppRadius.all(AppRadius.md),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 7, 8, 5),
            child: media != null
                ? _TrackedActivity(
                    media: media,
                    status: status,
                    actions: actions,
                  )
                : _ActivityProse(
                    body: body,
                    markup: item.markup == null
                        ? null
                        : _parsedMarkup ??= AniListMarkup.parse(
                            item.markup!,
                            spoilerLabel: context.t('Spoiler'),
                          ),
                    actions: actions,
                  ),
          ),
        ),
      ],
    );
  }

  Future<void> _runMutation(
    Future<void> Function(AniListApiClient) run,
    AniListActivity updated,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    // Capture the owner callback so an update still applies if this lazy tile
    // scrolls offscreen while AniList is processing the request.
    final onChanged = widget.onChanged;
    try {
      await run(ref.read(aniListProfileClientProvider));
      onChanged?.call(updated);
      if (!mounted) return;
      setState(() => _updated = updated);
      if (widget.query case final query?) {
        ref.invalidate(aniListActivitiesProvider(query));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tf('AniList action failed: {error}', {'error': error}),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class _ActivityHeader extends StatelessWidget {
  const _ActivityHeader({required this.item});

  final AniListActivity item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final recipient = item.secondaryUser;
    final isMessage = item.type == 'MESSAGE';
    final role = switch (item.type) {
      'ANIME_LIST' => 'Anime update',
      'MANGA_LIST' => 'Manga update',
      'MESSAGE' => 'Message',
      _ => 'Post',
    };
    final author = Wrap(
      spacing: AppSpacing.xs,
      runSpacing: 1,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _ActivityUserName(user: item.primaryUser),
        if (isMessage && recipient != null && recipient.id > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: context.t('Message'),
                child: Icon(
                  Icons.arrow_forward_rounded,
                  size: 13,
                  color: muted,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: _ActivityUserName(user: recipient, recipient: true),
              ),
            ],
          )
        else
          AppText(
            '· ${context.t(role)}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: muted,
              letterSpacing: 0,
            ),
          ),
        if (item.isPinned || (isMessage && item.isPrivate))
          Tooltip(
            message: context.t(
              item.isPinned ? 'Pinned activity' : 'Private message',
            ),
            child: Icon(
              item.isPinned
                  ? Icons.push_pin_outlined
                  : Icons.lock_outline_rounded,
              size: 13,
              color: muted,
            ),
          ),
      ],
    );
    return Row(
      key: const ValueKey('activity-header'),
      children: [
        _ActivityAvatar(user: item.primaryUser),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.start,
            spacing: AppSpacing.sm,
            overflowSpacing: 2,
            children: [
              author,
              _ActivityTimestamp(date: item.createdAt),
            ],
          ),
        ),
      ],
    );
  }
}

class _ActivityAvatar extends StatelessWidget {
  const _ActivityAvatar({required this.user});

  final AniListUserSnippet user;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final url = user.avatarUrl;
    final avatar = CircleAvatar(
      radius: 14,
      backgroundColor: theme.colorScheme.surfaceContainerHighest,
      foregroundImage: url == null || url.isEmpty
          ? null
          : CachedNetworkImageProvider(url),
      child: Icon(
        Icons.person_rounded,
        size: 16,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    if (user.id <= 0) return avatar;
    return Tooltip(
      message: user.name,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => context.push(AppRoutes.profileUserPath(user.id)),
        child: avatar,
      ),
    );
  }
}

class _ActivityUserName extends StatelessWidget {
  const _ActivityUserName({required this.user, this.recipient = false});

  final bool recipient;

  final AniListUserSnippet user;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: AppRadius.all(AppRadius.sm),
      onTap: user.id > 0
          ? () => context.push(AppRoutes.profileUserPath(user.id))
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: AppText(
          user.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            color: recipient ? theme.colorScheme.primary : null,
            fontWeight: recipient ? FontWeight.w600 : FontWeight.w700,
            letterSpacing: 0,
          ),
        ),
      ),
    );
  }
}

class _ActivityTimestamp extends StatelessWidget {
  const _ActivityTimestamp({required this.date});

  final DateTime? date;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      letterSpacing: 0,
    );
    final localDate = date?.toLocal();
    if (localDate == null) return Text(context.t('Unknown time'), style: style);
    final locale = MaterialLocalizations.of(context);
    final time = locale.formatTimeOfDay(
      TimeOfDay.fromDateTime(localDate),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final fullDate = locale.formatShortDate(localDate);
    final displayDate = localDate.year == DateTime.now().year
        ? locale.formatShortMonthDay(localDate)
        : fullDate;
    return Tooltip(
      message: '$fullDate · $time',
      child: Text('$displayDate · $time', style: style),
    );
  }
}

class _ActivityProse extends StatelessWidget {
  const _ActivityProse({
    required this.body,
    required this.markup,
    required this.actions,
  });

  final String body;
  final AniListMarkup? markup;
  final Widget actions;

  @override
  Widget build(BuildContext context) {
    if (body.isEmpty && markup == null) return actions;
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(height: 1.4, letterSpacing: 0);
    final text = Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: (style?.fontSize ?? 14) * 46),
        child: markup == null
            ? AppText(body, style: style)
            : AniListRichText(markup!, style: style),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 564 &&
            MediaQuery.textScalerOf(context).scale(14) <= 19) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: _activityActionExtent,
                  ),
                  child: text,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              actions,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            text,
            const SizedBox(height: AppSpacing.xs),
            actions,
          ],
        );
      },
    );
  }
}

class _TrackedActivity extends ConsumerWidget {
  const _TrackedActivity({
    required this.media,
    required this.status,
    required this.actions,
  });

  final MediaItem media;
  final String status;
  final Widget actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    void open() =>
        context.push(AppRoutes.mediaDetailsPath(media.id), extra: media);
    final details = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppText(
          localizedCatalogTitle(ref, media),
          style: AppFonts.forMediaTitle(
            media,
            theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 0,
              height: 1.25,
            ),
          ),
        ),
        if (status.isNotEmpty) ...[
          const SizedBox(height: 2),
          AppText(
            status,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              letterSpacing: 0,
            ),
          ),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 510 &&
            MediaQuery.textScalerOf(context).scale(14) <= 19;
        final posterWidth = wide
            ? (constraints.maxWidth * .055).clamp(46.0, 54.0)
            : (constraints.maxWidth * .136).clamp(36.0, 45.0);
        final poster = _ActivityPoster(item: media, width: posterWidth);

        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: InkWell(
                  onTap: open,
                  borderRadius: AppRadius.all(AppRadius.sm),
                  child: Row(
                    children: [
                      poster,
                      const SizedBox(width: AppSpacing.md),
                      Expanded(child: details),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              actions,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            InkWell(
              onTap: open,
              canRequestFocus: false,
              excludeFromSemantics: true,
              borderRadius: AppRadius.all(AppRadius.sm),
              child: poster,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InkWell(
                    onTap: open,
                    borderRadius: AppRadius.all(AppRadius.sm),
                    child: details,
                  ),
                  const SizedBox(height: 2),
                  actions,
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ActivityActions extends StatelessWidget {
  const _ActivityActions({
    required this.item,
    required this.busy,
    required this.onLike,
    required this.onSubscription,
  });

  final AniListActivity item;
  final bool busy;
  final VoidCallback onLike;
  final VoidCallback onSubscription;

  @override
  Widget build(BuildContext context) {
    const target = Size.square(_activityActionExtent);
    const iconSize = 16.0;
    const countPadding = EdgeInsets.symmetric(horizontal: 5);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final number = NumberFormat.compact(
      locale: Localizations.localeOf(context).toString(),
    );
    final countStyle = theme.textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final iconStyle = IconButton.styleFrom(
      foregroundColor: colors.onSurfaceVariant,
      visualDensity: VisualDensity.standard,
      minimumSize: target,
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    Widget counter(IconData icon, int value, {Color? color}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: iconSize, color: color),
        const SizedBox(width: AppSpacing.xs),
        Text(number.format(value), style: countStyle?.copyWith(color: color)),
      ],
    );

    final url = item.siteUrl;
    return Wrap(
      key: const ValueKey('activity-actions'),
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 1,
      children: [
        Tooltip(
          message: context.tf('Replies: {count}', {'count': item.replyCount}),
          child: Padding(
            padding: countPadding,
            child: counter(
              Icons.reply_all_rounded,
              item.replyCount,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        Tooltip(
          message: context.t(item.isLiked ? 'Unlike' : 'Like'),
          child: TextButton(
            style: TextButton.styleFrom(
              foregroundColor: item.isLiked
                  ? colors.primary
                  : colors.onSurfaceVariant,
              visualDensity: VisualDensity.standard,
              minimumSize: target,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: countPadding,
            ),
            onPressed: busy ? null : onLike,
            child: counter(
              item.isLiked
                  ? Icons.favorite_rounded
                  : Icons.favorite_outline_rounded,
              item.likeCount,
            ),
          ),
        ),
        IconButton(
          tooltip: context.t(item.isSubscribed ? 'Unsubscribe' : 'Subscribe'),
          onPressed: busy ? null : onSubscription,
          style: item.isSubscribed
              ? iconStyle.copyWith(
                  foregroundColor: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.disabled)
                        ? null
                        : colors.primary,
                  ),
                )
              : iconStyle,
          iconSize: iconSize,
          icon: Icon(
            item.isSubscribed
                ? Icons.notifications_active_rounded
                : Icons.notifications_none_rounded,
          ),
        ),
        if (url != null && url.isNotEmpty)
          IconButton(
            tooltip: context.t('Open on AniList'),
            onPressed: busy ? null : () => _openExternal(url),
            style: iconStyle,
            iconSize: iconSize,
            icon: const Icon(Icons.open_in_new_rounded),
          ),
      ],
    );
  }
}

class _ActivityPoster extends StatelessWidget {
  const _ActivityPoster({required this.item, required this.width});

  final MediaItem item;
  final double width;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fallback = Center(
      child: Icon(
        item.type == MediaType.manga
            ? Icons.menu_book_rounded
            : Icons.live_tv_rounded,
        size: 18,
        color: colors.onSurfaceVariant,
      ),
    );
    return ClipRRect(
      borderRadius: AppRadius.all(AppRadius.sm),
      child: SizedBox(
        width: width,
        height: width * 1.5,
        child: ColoredBox(
          color: colors.surfaceContainerHigh,
          child: item.posterUrl.isEmpty
              ? fallback
              : PosterImage(
                  imageUrl: item.posterUrl,
                  errorWidget: (_, _, _) => fallback,
                ),
        ),
      ),
    );
  }
}
