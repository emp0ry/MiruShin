part of 'profile_page.dart';

enum _ProfileMenuAction { settings, anilist, signOut }

class _ProfileOverview extends ConsumerWidget {
  const _ProfileOverview({required this.profile, required this.own});

  final AniListUserProfile profile;
  final bool own;

  String _route(String section) => own
      ? '/profile/$section'
      : AppRoutes.profileUserSectionPath(profile.id, section);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activityQuery = AniListActivitiesQuery.profilePreview(profile.id);
    final activity = ref.watch(aniListActivitiesProvider(activityQuery));
    final favourites = ref.watch(aniListProfileFavouritesProvider(profile.id));
    final activitySection = _ProfileRecentActivity(
      query: activityQuery,
      activity: activity,
      route: _route('activities'),
    );
    final summary = _ProfileSummary(
      profile: profile,
      route: _route('statistics'),
    );
    final genres = _ProfileGenres(profile: profile);
    final previews = _ProfileFavouritesPreview(
      profile: profile,
      own: own,
      favourites: favourites,
      route: _route('favourites'),
    );

    return AdaptivePage(
      maxWidth: 1360,
      bottomPadding: 0,
      child: RefreshIndicator(
        onRefresh: () async {
          await Future.wait<void>([
            (own
                    ? ref.refresh(aniListViewerProfileProvider.future)
                    : ref.refresh(
                        aniListUserProfileProvider(profile.id).future,
                      ))
                .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
            ref
                .refresh(aniListActivitiesProvider(activityQuery).future)
                .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
            ref
                .refresh(aniListProfileFavouritesProvider(profile.id).future)
                .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
          ]);
        },
        child: CustomScrollView(
          key: PageStorageKey(('profile-overview', profile.id)),
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: _ProfileIdentity(
                key: ValueKey(profile.id),
                profile: profile,
                own: own,
                socialRoute: _route('social'),
              ),
            ),
            SliverToBoxAdapter(
              child: _ProfileNavigation(
                routes: [
                  (
                    'Anime List',
                    own
                        ? '${AppRoutes.library}?type=anime'
                        : _route('anime-list'),
                  ),
                  (
                    'Manga List',
                    own
                        ? '${AppRoutes.library}?type=manga'
                        : _route('manga-list'),
                  ),
                  ('Favourites', _route('favourites')),
                  ('Statistics', _route('statistics')),
                  ('Social', _route('social')),
                  ('Reviews', _route('reviews')),
                ],
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.only(top: 18, bottom: 40),
              sliver: SliverToBoxAdapter(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final twoColumns =
                        box.maxWidth >= 820 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 19;
                    final showHistory = profile.activityHistory.isNotEmpty;
                    final history = _ProfileActivityHistory(
                      days: profile.activityHistory,
                    );
                    if (!twoColumns) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (showHistory) history,
                          summary,
                          activitySection,
                          genres,
                          previews,
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 3,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (showHistory) history,
                              activitySection,
                            ],
                          ),
                        ),
                        const SizedBox(width: 32),
                        Expanded(
                          flex: 2,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [summary, genres, previews],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfileIdentity extends ConsumerStatefulWidget {
  const _ProfileIdentity({
    required this.profile,
    required this.own,
    required this.socialRoute,
    super.key,
  });

  final AniListUserProfile profile;
  final bool own;
  final String socialRoute;

  @override
  ConsumerState<_ProfileIdentity> createState() => _ProfileIdentityState();
}

class _ProfileIdentityState extends ConsumerState<_ProfileIdentity> {
  bool? _following;
  bool _savingFollow = false;

  @override
  void didUpdateWidget(covariant _ProfileIdentity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile.isFollowing != widget.profile.isFollowing) {
      _following = null;
    }
  }

  Future<void> _toggleFollow() async {
    final id = widget.profile.id;
    setState(() => _savingFollow = true);
    try {
      final following = await ref
          .read(aniListProfileClientProvider)
          .toggleProfileFollow(id);
      if (!mounted) return;
      setState(() => _following = following);
      ref.invalidate(aniListUserProfileProvider(id));
      ref.invalidate(aniListViewerProfileProvider);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.t('Could not update following'))),
      );
    } finally {
      if (mounted) setState(() => _savingFollow = false);
    }
  }

  Future<void> _menuAction(_ProfileMenuAction action) async {
    switch (action) {
      case _ProfileMenuAction.settings:
        await context.push(AppRoutes.profileSettings);
      case _ProfileMenuAction.anilist:
        final url = widget.profile.siteUrl;
        if (url != null && url.isNotEmpty) await _openExternal(url);
      case _ProfileMenuAction.signOut:
        await ref.read(settingsProvider.notifier).disconnectAniList();
        if (mounted) {
          await _invalidateAniListScope(ref, clearMetadataCache: false);
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final profile = widget.profile;
    final own = widget.own;
    final number = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toString(),
    );
    final following = _following ?? profile.isFollowing;

    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 620;
        final avatarSize = compact ? 68.0 : 92.0;
        final overlap = compact ? 24.0 : 36.0;
        final inset = compact ? 8.0 : 20.0;
        final stackActions =
            box.maxWidth < 340 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        final banner = profile.bannerUrl?.trim() ?? '';
        final actions = Wrap(
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (own) const InboxButton(),
            if (!own && !profile.isBlocked) ...[
              if (following)
                OutlinedButton(
                  onPressed: _savingFollow ? null : _toggleFollow,
                  child: Text(context.t('Following')),
                )
              else
                FilledButton(
                  onPressed: _savingFollow ? null : _toggleFollow,
                  child: Text(context.t('Follow')),
                ),
              if (!profile.restrictMessagesToFollowing || profile.isFollower)
                IconButton(
                  tooltip: context.t('Private message'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => _ProfileMessageDialog(profile: profile),
                  ),
                  icon: const Icon(Icons.mail_outline_rounded, size: 20),
                ),
            ],
            if (own || (profile.siteUrl?.isNotEmpty ?? false))
              PopupMenuButton<_ProfileMenuAction>(
                tooltip: context.t(own ? 'Profile options' : 'More'),
                icon: const Icon(Icons.more_horiz_rounded, size: 22),
                onSelected: _menuAction,
                itemBuilder: (context) => [
                  if (own)
                    PopupMenuItem(
                      value: _ProfileMenuAction.settings,
                      child: Text(context.t('AniList Settings')),
                    ),
                  if (profile.siteUrl?.isNotEmpty ?? false)
                    PopupMenuItem(
                      value: _ProfileMenuAction.anilist,
                      child: Text(context.t('Open AniList')),
                    ),
                  if (own)
                    PopupMenuItem(
                      value: _ProfileMenuAction.signOut,
                      child: Text(context.t('Sign out')),
                    ),
                ],
              ),
          ],
        );
        final identity = Wrap(
          spacing: 10,
          runSpacing: 3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              header: true,
              child: Text(
                profile.name,
                style:
                    (compact
                            ? theme.textTheme.headlineSmall
                            : theme.textTheme.headlineMedium)
                        ?.copyWith(
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0,
                        ),
              ),
            ),
            if (!own && profile.isFollower)
              Text(
                context.t(following ? 'Mutual following' : 'Follows you'),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSecondaryContainer,
                  letterSpacing: 0,
                ),
              ),
          ],
        );
        final counts = Wrap(
          spacing: 14,
          runSpacing: 0,
          children: [
            for (final (count, label, followers) in [
              (
                profile.followers,
                profile.followers == 1 ? 'Follower' : 'Followers',
                true,
              ),
              (profile.following, 'Following', false),
            ])
              TextButton(
                onPressed: () => context.push(
                  followers
                      ? '${widget.socialRoute}?tab=followers'
                      : widget.socialRoute,
                ),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: colors.onSurfaceVariant,
                ),
                child: Text.rich(
                  TextSpan(
                    children: [
                      if (count != null)
                        TextSpan(
                          text: '${number.format(count)} ',
                          style: TextStyle(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      TextSpan(text: context.t(label)),
                    ],
                  ),
                ),
              ),
          ],
        );

        final avatar = DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            shape: BoxShape.circle,
          ),
          child: Padding(
            padding: EdgeInsets.all(banner.isEmpty ? 0 : 4),
            child: ClipOval(
              child: SizedBox.square(
                dimension: banner.isEmpty ? (compact ? 58 : 74) : avatarSize,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(
                      color: colors.surfaceContainerHigh,
                      child: Icon(
                        Icons.person_outline_rounded,
                        size: avatarSize * .45,
                      ),
                    ),
                    if (profile.avatarUrl?.trim().isNotEmpty ?? false)
                      PosterImage(imageUrl: profile.avatarUrl!),
                  ],
                ),
              ),
            ),
          ),
        );
        final back = PageBackButton(
          compact: true,
          onPressed: () => goBackOrGo(context, AppRoutes.profile),
        );
        final about = profile.about.trim();
        final showActions =
            own || !profile.isBlocked || (profile.siteUrl?.isNotEmpty ?? false);

        if (banner.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!own)
                Align(alignment: AlignmentDirectional.centerStart, child: back),
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(inset, 6, inset, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        avatar,
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [identity, counts],
                          ),
                        ),
                        if (!compact && !stackActions && showActions) ...[
                          const SizedBox(width: 8),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: box.maxWidth * .50,
                            ),
                            child: actions,
                          ),
                        ],
                      ],
                    ),
                    if ((compact || stackActions) && showActions)
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: actions,
                      ),
                    if (about.isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 710),
                        child: _ProfileBiography(text: about),
                      ),
                  ],
                ),
              ),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: (box.maxWidth * .21).clamp(120, 237) + overlap,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    bottom: overlap,
                    child: ClipRRect(
                      borderRadius: AppRadius.all(AppRadius.lg),
                      child: PosterImage(
                        imageUrl: banner,
                        placeholder: (_, _) =>
                            ColoredBox(color: colors.surfaceContainer),
                        errorWidget: (_, _, _) =>
                            ColoredBox(color: colors.surfaceContainer),
                      ),
                    ),
                  ),
                  if (!own)
                    PositionedDirectional(
                      top: 7,
                      start: 7,
                      child: Material(
                        color: colors.surface,
                        borderRadius: AppRadius.all(AppRadius.md),
                        child: back,
                      ),
                    ),
                  PositionedDirectional(bottom: 0, start: inset, child: avatar),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsetsDirectional.fromSTEB(inset, 4, inset, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (stackActions) ...[
                    identity,
                    if (showActions) actions,
                  ] else
                    Row(
                      children: [
                        Expanded(child: identity),
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: box.maxWidth * .62,
                          ),
                          child: actions,
                        ),
                      ],
                    ),
                  counts,
                  if (about.isNotEmpty)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 710),
                      child: _ProfileBiography(text: about),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ProfileBiography extends StatefulWidget {
  const _ProfileBiography({required this.text});

  final String text;

  @override
  State<_ProfileBiography> createState() => _ProfileBiographyState();
}

class _ProfileBiographyState extends State<_ProfileBiography> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(letterSpacing: 0);
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 2,
        )..layout(maxWidth: box.maxWidth);
        final overflows = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              maxLines: _expanded ? null : 2,
              overflow: _expanded ? null : TextOverflow.ellipsis,
              style: style,
            ),
            if (overflows)
              TextButton(
                onPressed: () => setState(() => _expanded = !_expanded),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 34),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(context.t(_expanded ? 'Show less' : 'Show more')),
              ),
          ],
        );
      },
    );
  }
}

class _ProfileMessageDialog extends ConsumerStatefulWidget {
  const _ProfileMessageDialog({required this.profile});

  final AniListUserProfile profile;

  @override
  ConsumerState<_ProfileMessageDialog> createState() =>
      _ProfileMessageDialogState();
}

class _ProfileMessageDialogState extends ConsumerState<_ProfileMessageDialog> {
  final _text = TextEditingController();
  bool _sending = false;
  bool _failed = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _failed = false;
    });
    try {
      await ref
          .read(aniListProfileClientProvider)
          .sendPrivateProfileMessage(widget.profile.id, _text.text);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      final sent = context.t('Message sent');
      Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text(sent)));
    } catch (_) {
      if (mounted) {
        setState(() {
          _sending = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_sending,
      child: AlertDialog(
        title: Text(context.t('Private message')),
        content: SizedBox(
          width: 410,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tf('Message to {name}', {'name': widget.profile.name}),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _text,
                autofocus: true,
                readOnly: _sending,
                minLines: 3,
                maxLines: 6,
                maxLength: 10000,
                onChanged: (_) => setState(() => _failed = false),
                decoration: InputDecoration(
                  hintText: context.t('Write a message'),
                  errorText: _failed
                      ? context.t('Could not send the message')
                      : null,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _sending ? null : () => Navigator.of(context).pop(),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: _sending || _text.text.trim().length < 2 ? null : _send,
            child: Text(context.t(_sending ? 'Sending…' : 'Send')),
          ),
        ],
      ),
    );
  }
}

class _ProfileNavigation extends StatelessWidget {
  const _ProfileNavigation({required this.routes});

  final List<(String, String)> routes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 38),
      foregroundColor: colors.onSurfaceVariant,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: theme.textTheme.labelLarge?.copyWith(letterSpacing: 0),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 9),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: colors.outlineVariant.withValues(alpha: .45),
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 1),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                selected: true,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 38),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: colors.primary, width: 2),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  child: Text(
                    context.t('Overview'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.onSurface,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0,
                    ),
                  ),
                ),
              ),
              for (final (label, route) in routes)
                TextButton(
                  style: style,
                  onPressed: () => context.push(route),
                  child: Text(context.t(label)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProfileBlock extends StatelessWidget {
  const _ProfileBlock({
    required this.title,
    required this.child,
    this.onOpen,
    this.action = 'View all',
  });

  final String title;
  final Widget child;
  final VoidCallback? onOpen;
  final String action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    context.t(title),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0,
                    ),
                  ),
                ),
              ),
              if (onOpen != null)
                TextButton(
                  onPressed: onOpen,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(context.t(action)),
                )
              else
                const SizedBox(height: 37),
            ],
          ),
          const SizedBox(height: 5),
          child,
        ],
      ),
    );
  }
}

class _ProfileRecentActivity extends StatelessWidget {
  const _ProfileRecentActivity({
    required this.query,
    required this.activity,
    required this.route,
  });

  final AniListActivitiesQuery query;
  final AsyncValue<AniListPagedChunk<AniListActivity>> activity;
  final String route;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.bodyMedium;
    return _ProfileBlock(
      title: 'Recent Activity',
      onOpen: () => context.push(route),
      child: activity.when(
        data: (page) => page.items.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(context.t('No recent activity'), style: text),
              )
            : Column(
                children: [
                  for (final item in page.items)
                    Padding(
                      key: ValueKey(item.id),
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _ActivityTile(item: item, query: query),
                    ),
                ],
              ),
        loading: () => const _ProfileProgress(),
        error: (_, _) => Consumer(
          builder: (context, ref, _) => _ProfileRetry(
            label: 'Could not load activity',
            onRetry: () => ref.invalidate(aniListActivitiesProvider(query)),
          ),
        ),
      ),
    );
  }
}

class _ProfileSummary extends StatelessWidget {
  const _ProfileSummary({required this.profile, required this.route});

  final AniListUserProfile profile;
  final String route;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final number = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toString(),
    );
    final decimal = NumberFormat(
      '0.#',
      Localizations.localeOf(context).toString(),
    );

    return _ProfileBlock(
      title: 'Statistics',
      action: 'Details',
      onOpen: () => context.push(route),
      child: Column(
        children: [
          for (final (stats, anime) in [
            (profile.animeStats, true),
            (profile.mangaStats, false),
          ])
            Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: AppRadius.all(AppRadius.md),
              ),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: Text(
                      context.t(anime ? 'Anime' : 'Manga'),
                      style: text.titleSmall?.copyWith(letterSpacing: 0),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 5,
                    child: Wrap(
                      spacing: 14,
                      runSpacing: 5,
                      alignment: WrapAlignment.end,
                      children: [
                        for (final (value, label) in [
                          (number.format(stats.count), 'Titles'),
                          (
                            number.format(
                              anime
                                  ? stats.episodesWatched
                                  : stats.chaptersRead,
                            ),
                            anime ? 'Episodes' : 'Chapters',
                          ),
                          if (stats.meanScore > 0)
                            (decimal.format(stats.meanScore), 'Mean score'),
                        ])
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                value,
                                style: text.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              Text(
                                context.t(label),
                                style: text.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                  letterSpacing: 0,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ProfileGenres extends StatelessWidget {
  const _ProfileGenres({required this.profile});

  final AniListUserProfile profile;

  @override
  Widget build(BuildContext context) {
    final anime = profile.animeStats.genres.where(
      (genre) => genre.label.isNotEmpty && genre.count > 0,
    );
    final manga = profile.mangaStats.genres.where(
      (genre) => genre.label.isNotEmpty && genre.count > 0,
    );
    if (anime.isEmpty && manga.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final number = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toString(),
    );
    return _ProfileBlock(
      title: 'Top genres',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (label, genres) in [('Anime', anime), ('Manga', manga)])
            if (genres.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.t(label), style: theme.textTheme.labelMedium),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final genre in genres.take(4))
                          DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.all(AppRadius.sm),
                              color: theme.colorScheme.surfaceContainer,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 5,
                              ),
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(text: context.t(genre.label)),
                                    TextSpan(
                                      text: '  ${number.format(genre.count)}',
                                      style: TextStyle(
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                                style: theme.textTheme.labelMedium?.copyWith(
                                  letterSpacing: 0,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _ProfileActivityHistory extends StatelessWidget {
  const _ProfileActivityHistory({required this.days});

  final List<AniListActivityDay> days;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final localizations = MaterialLocalizations.of(context);
    final locale = Localizations.localeOf(context).toString();
    final numbers = NumberFormat.decimalPattern(locale);
    final now = DateTime.now();
    final today = DateTime.utc(now.year, now.month, now.day);
    final startOfWeek = today.subtract(Duration(days: today.weekday - 1));
    final byDay = <DateTime, AniListActivityDay>{};
    for (final day in days) {
      final date = DateTime.fromMillisecondsSinceEpoch(day.date * 1000);
      final key = DateTime.utc(date.year, date.month, date.day);
      final existing = byDay[key];
      byDay[key] = (
        date: day.date,
        count: day.count + (existing?.count ?? 0),
        level: math.max(day.level, existing?.level ?? 0),
      );
    }

    Color fill(int level) => level == 0
        ? colors.surfaceContainerHigh
        : Color.lerp(
            colors.surfaceContainerHigh,
            colors.primary,
            switch (level) {
              1 => .34,
              2 => .54,
              3 => .73,
              4 => .88,
              _ => 1,
            },
          )!;

    return _ProfileBlock(
      title: 'Activity history',
      child: LayoutBuilder(
        builder: (context, box) {
          const gap = 3.0;
          final weeks = (box.maxWidth / 15).floor().clamp(12, 38);
          final cell = (box.maxWidth - gap * (weeks - 1)) / weeks;
          final first = startOfWeek.subtract(Duration(days: (weeks - 1) * 7));
          final monthStarts = <(int, DateTime)>[];
          for (var week = 0; week < weeks; week++) {
            final weekEnd = first.add(Duration(days: week * 7 + 6));
            final date = weekEnd.isAfter(today) ? today : weekEnd;
            if (week == 0 ||
                (date.month != monthStarts.last.$2.month && week > 1)) {
              monthStarts.add((week, date));
            }
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: theme.textTheme.labelSmall?.fontSize == null
                    ? 20
                    : MediaQuery.textScalerOf(
                            context,
                          ).scale(theme.textTheme.labelSmall!.fontSize!) +
                          7,
                child: Stack(
                  children: [
                    for (var i = 0; i < monthStarts.length; i++)
                      PositionedDirectional(
                        start:
                            i == monthStarts.length - 1 &&
                                monthStarts[i].$1 == weeks - 1
                            ? (weeks - 2) * (cell + gap)
                            : monthStarts[i].$1 * (cell + gap),
                        top: 0,
                        width:
                            ((i + 1 < monthStarts.length
                                        ? monthStarts[i + 1].$1
                                        : weeks) -
                                    monthStarts[i].$1) *
                                (cell + gap) -
                            gap +
                            (i == monthStarts.length - 1 &&
                                    monthStarts[i].$1 == weeks - 1
                                ? cell + gap
                                : 0),
                        child: Text(
                          DateFormat.MMM(locale).format(monthStarts[i].$2),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            letterSpacing: 0,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              for (var weekday = 0; weekday < 7; weekday++)
                Padding(
                  padding: EdgeInsets.only(bottom: weekday == 6 ? 0 : gap),
                  child: Row(
                    children: [
                      for (var week = 0; week < weeks; week++) ...[
                        if (week > 0) const SizedBox(width: gap),
                        Expanded(
                          child: Builder(
                            builder: (context) {
                              final date = first.add(
                                Duration(days: week * 7 + weekday),
                              );
                              if (date.isAfter(today)) {
                                return SizedBox(height: cell);
                              }
                              final entry = byDay[date];
                              final label = context
                                  .tf('{date} · {count} activities', {
                                    'date': localizations.formatFullDate(date),
                                    'count': numbers.format(entry?.count ?? 0),
                                  });
                              return Tooltip(
                                message: label,
                                child: Container(
                                  height: cell,
                                  decoration: BoxDecoration(
                                    color: fill(
                                      entry == null
                                          ? 0
                                          : math.max(entry.level, 1),
                                    ),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 7),
              Wrap(
                spacing: 5,
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(context.t('Less'), style: theme.textTheme.labelSmall),
                  for (var level = 0; level <= 5; level++)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: fill(level),
                        borderRadius: BorderRadius.circular(2),
                      ),
                      child: const SizedBox.square(dimension: 9),
                    ),
                  Text(context.t('More'), style: theme.textTheme.labelSmall),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ProfileFavouritesPreview extends ConsumerStatefulWidget {
  const _ProfileFavouritesPreview({
    required this.profile,
    required this.own,
    required this.favourites,
    required this.route,
  });

  final AniListUserProfile profile;
  final bool own;
  final AsyncValue<Map<AniListFavouriteKind, AniListPagedChunk<MediaItem>>>
  favourites;
  final String route;

  @override
  ConsumerState<_ProfileFavouritesPreview> createState() =>
      _ProfileFavouritesPreviewState();
}

class _ProfileFavouritesPreviewState
    extends ConsumerState<_ProfileFavouritesPreview> {
  AniListFavouriteKind? _selected;

  @override
  Widget build(BuildContext context) {
    final local = widget.own
        ? ref.watch(anilistFavoriteProvider)
        : const <String, bool>{};
    final additions = widget.own
        ? ref.watch(aniListRecentlyFavouritedItemsProvider)
        : const <String, MediaItem>{};

    return widget.favourites.when(
      data: (favourites) {
        final available = <AniListFavouriteKind, List<MediaItem>>{};
        bool? favouriteState(MediaItem item) => localFavoriteFor(
          local,
          MediaIdentity.fromExternalIds(item.externalIds, mediaId: item.id),
        );
        for (final kind in AniListFavouriteKind.values) {
          final remote = favourites[kind]?.items ?? const <MediaItem>[];
          final ids = remote.map(aniListMediaIdOf).toSet();
          final items = [
            for (final item in remote)
              if (!kind.isMedia || favouriteState(item) != false) item,
            if (kind.isMedia)
              for (final item in additions.values)
                if (isAniListMangaItem(item) ==
                        (kind == AniListFavouriteKind.manga) &&
                    !ids.contains(aniListMediaIdOf(item)) &&
                    favouriteState(item) != false)
                  item,
          ];
          if (items.isNotEmpty) available[kind] = items;
        }
        if (available.isEmpty) return const SizedBox.shrink();
        final kind = available.containsKey(_selected)
            ? _selected!
            : available.keys.first;
        final items = available[kind]!;
        return _ProfileBlock(
          title: 'Favourites',
          onOpen: () => context.push('${widget.route}?category=${kind.name}'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (available.length > 1)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final option in available.keys)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                            end: 6,
                            bottom: 6,
                          ),
                          child: ChoiceChip(
                            selected: kind == option,
                            showCheckmark: false,
                            label: Text(context.t(option.label)),
                            onSelected: (_) =>
                                setState(() => _selected = option),
                          ),
                        ),
                    ],
                  ),
                ),
              if (kind == AniListFavouriteKind.studios)
                Wrap(
                  children: [
                    for (final item in items.take(4))
                      TextButton(
                        onPressed: () => context.push(
                          AppRoutes.mediaDetailsPath(item.id),
                          extra: item,
                        ),
                        child: Text(item.title),
                      ),
                  ],
                )
              else
                LayoutBuilder(
                  builder: (context, box) {
                    const gap = 8.0;
                    final columns = (box.maxWidth / 99).floor().clamp(2, 4);
                    final width =
                        (box.maxWidth - (columns - 1) * gap) / columns;
                    return Wrap(
                      spacing: gap,
                      runSpacing: 4,
                      children: [
                        for (final item in items.take(columns))
                          SizedBox(
                            width: width,
                            height: MediaPosterCard.extentFor(context, width),
                            child: MediaPosterCard(
                              item: item,
                              compact: true,
                              showMediaFacts: false,
                              placeholderIcon: kind.placeholderIcon,
                              onTap: () => context.push(
                                AppRoutes.mediaDetailsPath(item.id),
                                extra: item,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
            ],
          ),
        );
      },
      loading: () =>
          const _ProfileBlock(title: 'Favourites', child: _ProfileProgress()),
      error: (_, _) => _ProfileBlock(
        title: 'Favourites',
        child: _ProfileRetry(
          label: 'Could not load favourites',
          onRetry: () => ref.invalidate(
            aniListProfileFavouritesProvider(widget.profile.id),
          ),
        ),
      ),
    );
  }
}

class _ProfileProgress extends StatelessWidget {
  const _ProfileProgress();

  @override
  Widget build(BuildContext context) => const Align(
    alignment: AlignmentDirectional.centerStart,
    child: Padding(
      padding: EdgeInsets.all(10),
      child: SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );
}

class _ProfileRetry extends StatelessWidget {
  const _ProfileRetry({required this.label, required this.onRetry});

  final String label;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Wrap(
      spacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(context.t(label)),
        TextButton(onPressed: onRetry, child: Text(context.t('Retry'))),
      ],
    ),
  );
}

class ProfileMediaListPage extends ConsumerStatefulWidget {
  const ProfileMediaListPage({
    required this.userId,
    required this.anime,
    super.key,
  });

  final int userId;
  final bool anime;

  @override
  ConsumerState<ProfileMediaListPage> createState() =>
      _ProfileMediaListPageState();
}

class _ProfileMediaListPageState extends ConsumerState<ProfileMediaListPage> {
  int? _folder;

  @override
  Widget build(BuildContext context) {
    final provider = aniListPublicMediaListProvider((
      userId: widget.userId,
      anime: widget.anime,
    ));
    final folders = ref.watch(provider);
    final title = widget.anime ? 'Anime List' : 'Manga List';
    return AdaptivePage(
      bottomPadding: 0,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  PageBackButton(
                    onPressed: () => goBackOrGo(
                      context,
                      AppRoutes.profileUserPath(widget.userId),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: PageHeading(context.t(title))),
                ],
              ),
            ),
          ),
          ...folders.when(
            loading: () => [
              const SliverToBoxAdapter(child: _ProfileProgress()),
            ],
            error: (_, _) => [
              SliverToBoxAdapter(
                child: _ProfileRetry(
                  label: 'Could not load the list',
                  onRetry: () => ref.invalidate(provider),
                ),
              ),
            ],
            data: (data) {
              final visible = [
                for (final folder in data)
                  (
                    name: folder.status != null
                        ? context.t(folder.status!.label)
                        : folder.name,
                    entries: folder.entries
                        .where((entry) => !entry.private)
                        .toList(),
                  ),
              ].where((folder) => folder.entries.isNotEmpty).toList();
              if (visible.isEmpty) {
                return [
                  const SliverToBoxAdapter(
                    child: NeutralPlaceholder(
                      title: 'No public titles',
                      message: 'This list has no publicly visible entries.',
                      icon: Icons.video_library_outlined,
                      height: 190,
                    ),
                  ),
                ];
              }
              final current = _folder != null && _folder! < visible.length
                  ? _folder
                  : null;
              final entries = current == null
                  ? {
                      for (final folder in visible)
                        for (final entry in folder.entries)
                          entry.mediaItem.id: entry,
                    }.values.toList()
                  : visible[current].entries;
              final number = NumberFormat.decimalPattern(
                Localizations.localeOf(context).toString(),
              );
              return [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 13),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (var index = -1; index < visible.length; index++)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 7),
                              child: ChoiceChip(
                                label: Text(
                                  index < 0
                                      ? context.t('All')
                                      : '${visible[index].name} · ${number.format(visible[index].entries.length)}',
                                ),
                                selected: current == (index < 0 ? null : index),
                                showCheckmark: false,
                                onSelected: (_) => setState(
                                  () => _folder = index < 0 ? null : index,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                SliverLayoutBuilder(
                  builder: (context, constraints) => SliverGrid.builder(
                    gridDelegate: MediaPosterCard.gridDelegateFor(
                      context,
                      constraints.crossAxisExtent,
                    ),
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final item = entries[index].mediaItem;
                      return MediaPosterCard(
                        item: item,
                        onTap: () => context.push(
                          AppRoutes.mediaDetailsPath(item.id),
                          extra: item,
                        ),
                      );
                    },
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 30)),
              ];
            },
          ),
        ],
      ),
    );
  }
}
