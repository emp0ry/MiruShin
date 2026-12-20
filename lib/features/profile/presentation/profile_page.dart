import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/responsive/responsive_grid.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/catalog_search_field.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/media_poster_card.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/page_refresh_indicator.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/tv_text_field_focus.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/anilist_markup.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../library/presentation/library_collection.dart';
import '../../library/presentation/library_collection_controls.dart';
import '../../media_details/application/anilist_connections.dart';
import '../../media_details/presentation/catalog_entity_card.dart';
import '../../media_details/presentation/poster_fullscreen_viewer.dart';
import '../../metadata/application/metadata_cache_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../notifications/airing_notification_scope.dart';
import '../../notifications/web_airing.dart';
import '../../player/application/player_settings.dart';
import '../../player/domain/player_models.dart';
import '../../settings/application/settings_state.dart';
import '../../settings/presentation/widgets/settings_widgets.dart';
import '../../tracking/application/anilist_favorite_provider.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/data/anilist_api_client.dart';
import '../../tracking/domain/anilist_connections.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../tracking/presentation/anilist_login_flow.dart';
import '../application/anilist_profile_provider.dart';
import '../application/anilist_user_settings_provider.dart';
import '../domain/anilist_profile_models.dart';
import '../domain/statistics_scores.dart';
import 'notification_inbox.dart';
import 'widgets/anilist_rich_text.dart';

part 'activities_page.dart';
part 'favourites_page.dart';
part 'profile_collection_widgets.dart';
part 'profile_media_list_page.dart';
part 'profile_overview.dart';
part 'statistics_page.dart';

class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final SettingsState settings = ref.watch(settingsProvider);
    if (mode != CatalogMode.anilist) {
      return AdaptivePage(
        child: NeutralPlaceholder(
          title: context.t('Profile'),
          message: context.t(
            'Profile is only available while the AniList catalog is active.',
          ),
          icon: Icons.person_off_rounded,
          height: 340,
          action: FilledButton(
            onPressed: () => context.go(AppRoutes.settings),
            child: Text(context.t('Settings')),
          ),
        ),
      );
    }

    if (!settings.hasAniListSession) {
      return AdaptivePage(
        maxWidth: 1040,
        child: ListView(
          children: <Widget>[
            PageHeading(context.t('Profile')),
            const SizedBox(height: AppSpacing.lg),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const CircleAvatar(
                    radius: 26,
                    child: Icon(Icons.person_outline_rounded),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    context.t('AniList not connected'),
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    context.t(
                      'Sign in with AniList to see your profile and activity.',
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Wrap(
                    spacing: AppSpacing.sm,
                    children: [
                      FilledButton.icon(
                        onPressed: () => loginAniList(context, ref),
                        icon: const Icon(Icons.login_rounded),
                        label: Text(context.t('Sign in')),
                      ),
                      TextButton(
                        onPressed: () => context.go(AppRoutes.library),
                        child: Text(context.t('Library')),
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

    return const _ProfileLoader();
  }
}

class ProfileUserPage extends ConsumerWidget {
  const ProfileUserPage({required this.userId, super.key});

  final int userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (userId <= 0) {
      return const _SignedOutProfilePage(title: 'Profile');
    }
    final own = ref.watch(aniListViewerIdProvider) == userId;
    return _ProfileLoader(userId: own ? null : userId);
  }
}

class _ProfileLoader extends ConsumerWidget {
  const _ProfileLoader({this.userId});
  final int? userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = this.userId;
    final own = userId == null;
    final provider = own
        ? aniListViewerProfileProvider
        : aniListUserProfileProvider(userId);
    return ref
        .watch(provider)
        .when(
          skipLoadingOnRefresh: true,
          data: (profile) => profile == null
              ? const AdaptivePage(
                  child: _EmptyPlaceholder(
                    title: 'User not found',
                    message: 'AniList did not return a profile for this user.',
                  ),
                )
              : _ProfileOverview(profile: profile, own: own),
          loading: () => const AdaptivePage(
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, _) => AdaptivePage(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (!own)
                      PageBackButton(
                        onPressed: () => goBackOrGo(context, AppRoutes.profile),
                      ),
                    Expanded(child: PageHeading(context.t('Profile'))),
                    if (own) ...[
                      const InboxButton(),
                      IconButton(
                        tooltip: context.t('AniList Settings'),
                        onPressed: () =>
                            context.push(AppRoutes.profileSettings),
                        icon: const Icon(Icons.settings_outlined),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 16),
                _ProfileRetry(
                  label: 'Could not load the profile',
                  onRetry: () => ref.invalidate(provider),
                ),
              ],
            ),
          ),
        );
  }
}

class ProfileFeedPage extends ConsumerStatefulWidget {
  const ProfileFeedPage({super.key});

  @override
  ConsumerState<ProfileFeedPage> createState() => _ProfileFeedPageState();
}

class _ProfileFeedPageState extends ConsumerState<ProfileFeedPage> {
  final List<AniListActivity> _items = <AniListActivity>[];
  late final ScrollController _scrollController;
  int _currentPage = 0;
  int _loadEpoch = 0;
  bool _loading = false;
  bool _hasMore = true;
  bool _followingOnly = false;
  bool _useBroadGlobalFeed = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController()..addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _loadPage(1, reset: true),
    );
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _loading || !_hasMore) return;
    final ScrollPosition position = _scrollController.position;
    if (position.maxScrollExtent - position.pixels < 900) {
      _loadPage(_currentPage + 1);
    }
  }

  void _loadMoreIfNeeded() {
    if (!mounted || !_scrollController.hasClients || _loading || !_hasMore) {
      return;
    }
    final ScrollPosition position = _scrollController.position;
    if (position.maxScrollExtent - position.pixels < 900) {
      _loadPage(_currentPage + 1);
    }
  }

  Future<void> _loadPage(int page, {bool reset = false}) async {
    if (!mounted || !ref.read(aniListSignedInProvider)) return;
    if (_loading && !reset) return;
    final int epoch = reset ? ++_loadEpoch : _loadEpoch;
    final bool followingOnly = _followingOnly;
    final int? viewerId = ref.read(aniListViewerIdProvider);
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _items.clear();
        _currentPage = 0;
        _hasMore = true;
      }
    });
    try {
      final AniListApiClient client = ref.read(aniListProfileClientProvider);
      AniListPagedChunk<AniListActivity> chunk;
      if (!followingOnly && _useBroadGlobalFeed) {
        chunk = await _fetchBroadGlobalFeed(client, page);
      } else {
        chunk = await client.fetchActivities(
          userIdNot: viewerId,
          isFollowing: followingOnly,
          hasRepliesOrText: followingOnly ? null : true,
          typeIn: const <String>['TEXT', 'ANIME_LIST', 'MANGA_LIST'],
          page: page,
        );
        if (!followingOnly && chunk.items.isEmpty) {
          _useBroadGlobalFeed = true;
          chunk = await _fetchBroadGlobalFeed(client, page);
        }
      }
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        final Set<int> ids = _items
            .map((AniListActivity item) => item.id)
            .toSet();
        _items.addAll(
          chunk.items.where(
            (AniListActivity item) =>
                item.primaryUser.id != viewerId && ids.add(item.id),
          ),
        );
        _currentPage = page;
        _hasMore = chunk.hasNextPage;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadMoreIfNeeded());
    } catch (error) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<AniListPagedChunk<AniListActivity>> _fetchBroadGlobalFeed(
    AniListApiClient client,
    int page,
  ) {
    return client.fetchActivities(
      typeIn: const <String>['TEXT', 'ANIME_LIST', 'MANGA_LIST'],
      page: page,
      authenticated: false,
    );
  }

  void _setFollowingOnly(bool value) {
    if (_followingOnly == value) return;
    setState(() {
      _followingOnly = value;
      if (!value) _useBroadGlobalFeed = false;
    });
    _loadPage(1, reset: true);
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(aniListSignedInProvider)) {
      return const _SignedOutProfilePage(title: 'Feed');
    }
    return AdaptivePage(
      onRefresh: () => _loadPage(1, reset: true),
      child: CustomScrollView(
        physics: AdaptivePage.refreshPhysics,
        controller: _scrollController,
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _ProfileBackHeader(
                  title: 'Feed',
                  subtitle: 'The AniList activity feed.',
                ),
                const SizedBox(height: AppSpacing.xl),
                Wrap(
                  spacing: AppSpacing.md,
                  runSpacing: AppSpacing.sm,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: <ButtonSegment<bool>>[
                        ButtonSegment<bool>(
                          value: false,
                          icon: const Icon(Icons.public_rounded),
                          label: Text(context.t('Global')),
                        ),
                        ButtonSegment<bool>(
                          value: true,
                          icon: const Icon(Icons.people_outline_rounded),
                          label: Text(context.t('Following')),
                        ),
                      ],
                      selected: <bool>{_followingOnly},
                      onSelectionChanged: (Set<bool> values) {
                        _setFollowingOnly(values.first);
                      },
                    ),
                    FilledButton.icon(
                      onPressed: () async {
                        if (await _showStatusComposer(context, ref) &&
                            mounted) {
                          await _loadPage(1, reset: true);
                        }
                      },
                      icon: const Icon(Icons.edit_outlined),
                      label: Text(context.t('New Post')),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
              ],
            ),
          ),
          _ActivityFeedSliver(
            items: _items
                .where(ref.watch(aniListProfileClientProvider).allowsActivity)
                .toList(),
            loading: _loading,
            hasMore: _hasMore,
            error: _error,
          ),
        ],
      ),
    );
  }
}

class ProfileSocialPage extends ConsumerStatefulWidget {
  const ProfileSocialPage({this.userId, this.followers = false, super.key});

  final int? userId;
  final bool followers;

  @override
  ConsumerState<ProfileSocialPage> createState() => _ProfileSocialPageState();
}

class _ProfileSocialPageState extends ConsumerState<ProfileSocialPage> {
  late int _tab = widget.followers ? 1 : 0;
  final _startedTabs = <int>{};
  final _failedTabs = <int>{};

  // Following
  final List<AniListUserSnippet> _followingItems = <AniListUserSnippet>[];
  int _followingPage = 0;
  bool _followingLoading = false;
  bool _followingHasMore = true;

  // Followers
  final List<AniListUserSnippet> _followerItems = <AniListUserSnippet>[];
  int _followerPage = 0;
  bool _followerLoading = false;
  bool _followerHasMore = true;

  // Threads
  final List<AniListForumThread> _threadItems = <AniListForumThread>[];
  int _threadPage = 0;
  bool _threadLoading = false;
  bool _threadHasMore = true;

  // Comments
  final List<AniListForumComment> _commentItems = <AniListForumComment>[];
  int _commentPage = 0;
  bool _commentLoading = false;
  bool _commentHasMore = true;

  int? get _viewerId => widget.userId ?? ref.read(aniListViewerIdProvider);

  void _loadTab(int tab, {bool reset = false}) {
    if (!mounted || _viewerId == null) return;
    switch (tab) {
      case 0:
        unawaited(_loadFollowing(reset ? 1 : _followingPage + 1, reset: reset));
      case 1:
        unawaited(_loadFollowers(reset ? 1 : _followerPage + 1, reset: reset));
      case 2:
        unawaited(_loadThreads(reset ? 1 : _threadPage + 1, reset: reset));
      case 3:
        unawaited(_loadComments(reset ? 1 : _commentPage + 1, reset: reset));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadTab(_tab, reset: true);
    });
  }

  Future<void> _loadFollowing(int page, {bool reset = false}) async {
    final int? userId = _viewerId;
    if (userId == null || !mounted) return;
    setState(() {
      _startedTabs.add(0);
      _failedTabs.remove(0);
      _followingLoading = true;
      if (reset) {
        _followingItems.clear();
        _followingPage = 0;
        _followingHasMore = true;
      }
    });
    try {
      final AniListPagedChunk<AniListUserSnippet> chunk = await ref
          .read(aniListProfileClientProvider)
          .fetchSocialUsers(userId: userId, following: true, page: page);
      if (!mounted) return;
      setState(() {
        _followingItems.addAll(chunk.items);
        _followingPage = page;
        _followingHasMore = chunk.hasNextPage;
        _followingLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _followingLoading = false;
          _failedTabs.add(0);
        });
      }
    }
  }

  Future<void> _loadFollowers(int page, {bool reset = false}) async {
    final int? userId = _viewerId;
    if (userId == null || !mounted) return;
    setState(() {
      _startedTabs.add(1);
      _failedTabs.remove(1);
      _followerLoading = true;
      if (reset) {
        _followerItems.clear();
        _followerPage = 0;
        _followerHasMore = true;
      }
    });
    try {
      final AniListPagedChunk<AniListUserSnippet> chunk = await ref
          .read(aniListProfileClientProvider)
          .fetchSocialUsers(userId: userId, following: false, page: page);
      if (!mounted) return;
      setState(() {
        _followerItems.addAll(chunk.items);
        _followerPage = page;
        _followerHasMore = chunk.hasNextPage;
        _followerLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _followerLoading = false;
          _failedTabs.add(1);
        });
      }
    }
  }

  Future<void> _loadThreads(int page, {bool reset = false}) async {
    final int? userId = _viewerId;
    if (userId == null || !mounted) return;
    setState(() {
      _startedTabs.add(2);
      _failedTabs.remove(2);
      _threadLoading = true;
      if (reset) {
        _threadItems.clear();
        _threadPage = 0;
        _threadHasMore = true;
      }
    });
    try {
      final AniListPagedChunk<AniListForumThread> chunk = await ref
          .read(aniListProfileClientProvider)
          .fetchSocialThreads(userId: userId, page: page);
      if (!mounted) return;
      setState(() {
        _threadItems.addAll(chunk.items);
        _threadPage = page;
        _threadHasMore = chunk.hasNextPage;
        _threadLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _threadLoading = false;
          _failedTabs.add(2);
        });
      }
    }
  }

  Future<void> _loadComments(int page, {bool reset = false}) async {
    final int? userId = _viewerId;
    if (userId == null || !mounted) return;
    setState(() {
      _startedTabs.add(3);
      _failedTabs.remove(3);
      _commentLoading = true;
      if (reset) {
        _commentItems.clear();
        _commentPage = 0;
        _commentHasMore = true;
      }
    });
    try {
      final AniListPagedChunk<AniListForumComment> chunk = await ref
          .read(aniListProfileClientProvider)
          .fetchSocialComments(userId: userId, page: page);
      if (!mounted) return;
      setState(() {
        _commentItems.addAll(chunk.items);
        _commentPage = page;
        _commentHasMore = chunk.hasNextPage;
        _commentLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _commentLoading = false;
          _failedTabs.add(3);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final int? viewerId = ref.watch(aniListViewerIdProvider);
    if (viewerId == null) {
      return const _SignedOutProfilePage(title: 'Social');
    }
    return _ProfileSubpage(
      title: 'Social',
      subtitle: 'Following, followers, forum threads, and comments.',
      backTo: widget.userId == null
          ? AppRoutes.profile
          : AppRoutes.profileUserPath(widget.userId!),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<int>(
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(context.t('Following')),
                  icon: const Icon(Icons.people_alt_outlined),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(context.t('Followers')),
                  icon: const Icon(Icons.person_add_alt_1_outlined),
                ),
                ButtonSegment<int>(
                  value: 2,
                  label: Text(context.t('Threads')),
                  icon: const Icon(Icons.forum_outlined),
                ),
                ButtonSegment<int>(
                  value: 3,
                  label: Text(context.t('Comments')),
                  icon: const Icon(Icons.chat_bubble_outline_rounded),
                ),
              ],
              selected: <int>{_tab},
              onSelectionChanged: (Set<int> value) {
                final tab = value.first;
                setState(() => _tab = tab);
                if (!_startedTabs.contains(tab)) _loadTab(tab, reset: true);
              },
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          _failedTabs.contains(_tab)
              ? _ProfileRetry(
                  label: 'Could not load social activity',
                  onRetry: () => _loadTab(_tab),
                )
              : switch (_tab) {
                  0 => _SocialSection(
                    key: const ValueKey<String>('following'),
                    title: 'Following',
                    items: _followingItems,
                    loading: _followingLoading || !_startedTabs.contains(0),
                    hasMore: _followingHasMore,
                    onLoadMore: () => _loadFollowing(_followingPage + 1),
                  ),
                  1 => _SocialSection(
                    key: const ValueKey<String>('followers'),
                    title: 'Followers',
                    items: _followerItems,
                    loading: _followerLoading || !_startedTabs.contains(1),
                    hasMore: _followerHasMore,
                    onLoadMore: () => _loadFollowers(_followerPage + 1),
                  ),
                  2 => _ForumThreadSection(
                    key: const ValueKey<String>('threads'),
                    items: _threadItems,
                    loading: _threadLoading || !_startedTabs.contains(2),
                    hasMore: _threadHasMore,
                    onLoadMore: () => _loadThreads(_threadPage + 1),
                  ),
                  _ => _ForumCommentSection(
                    key: const ValueKey<String>('comments'),
                    items: _commentItems,
                    loading: _commentLoading || !_startedTabs.contains(3),
                    hasMore: _commentHasMore,
                    onLoadMore: () => _loadComments(_commentPage + 1),
                  ),
                },
        ],
      ),
    );
  }
}

class ProfileReviewsPage extends ConsumerStatefulWidget {
  const ProfileReviewsPage({this.userId, super.key});

  final int? userId;

  @override
  ConsumerState<ProfileReviewsPage> createState() => _ProfileReviewsPageState();
}

class _ProfileReviewsPageState extends ConsumerState<ProfileReviewsPage> {
  String _sort = 'CREATED_AT_DESC';
  String? _mediaType;

  final List<AniListReviewItem> _items = <AniListReviewItem>[];
  int _currentPage = 0;
  bool _loading = true;
  bool _failed = false;
  int _request = 0;
  bool _hasMore = true;
  int? _viewerId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _viewerId = widget.userId ?? ref.read(aniListViewerIdProvider);
      if (_viewerId != null) _loadPage(1, reset: true);
    });
  }

  Future<void> _loadPage(int page, {bool reset = false}) async {
    final int? userId = _viewerId;
    if (userId == null || !mounted) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _failed = false;
      if (reset) {
        _items.clear();
        _currentPage = 0;
        _hasMore = true;
      }
    });
    try {
      final AniListPagedChunk<AniListReviewItem> chunk = await ref
          .read(aniListProfileClientProvider)
          .fetchUserReviews(
            userId: userId,
            sort: _sort,
            mediaType: _mediaType,
            page: page,
          );
      if (!mounted || request != _request) return;
      setState(() {
        _items.addAll(chunk.items);
        _currentPage = page;
        _hasMore = chunk.hasNextPage;
        _loading = false;
      });
    } catch (_) {
      if (mounted && request == _request) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  void _setSort(String sort) {
    setState(() => _sort = sort);
    _loadPage(1, reset: true);
  }

  void _setMediaType(String? type) {
    setState(() => _mediaType = type);
    _loadPage(1, reset: true);
  }

  @override
  Widget build(BuildContext context) {
    final int? viewerId = ref.watch(aniListViewerIdProvider);
    if (viewerId == null) {
      return const _SignedOutProfilePage(title: 'Reviews');
    }
    return _ProfileSubpage(
      title: 'Reviews',
      subtitle: 'Recent reviews published on AniList.',
      backTo: widget.userId == null
          ? AppRoutes.profile
          : AppRoutes.profileUserPath(widget.userId!),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.md,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              DropdownButton<String>(
                value: _sort,
                items: <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(
                    value: 'CREATED_AT_DESC',
                    child: Text(context.t('Newest')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'CREATED_AT',
                    child: Text(context.t('Oldest')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'RATING_DESC',
                    child: Text(context.t('Highest Rated')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'RATING',
                    child: Text(context.t('Lowest Rated')),
                  ),
                ],
                onChanged: (String? value) {
                  if (value != null) _setSort(value);
                },
              ),
              SegmentedButton<String>(
                segments: <ButtonSegment<String>>[
                  ButtonSegment<String>(
                    value: 'ALL',
                    label: Text(context.t('All')),
                    icon: const Icon(Icons.all_inclusive_rounded),
                  ),
                  ButtonSegment<String>(
                    value: 'ANIME',
                    label: Text(context.t('Anime')),
                    icon: const Icon(Icons.live_tv_rounded),
                  ),
                  ButtonSegment<String>(
                    value: 'MANGA',
                    label: Text(context.t('Manga')),
                    icon: const Icon(Icons.menu_book_rounded),
                  ),
                ],
                selected: <String>{_mediaType ?? 'ALL'},
                onSelectionChanged: (Set<String> value) {
                  final String next = value.first;
                  _setMediaType(next == 'ALL' ? null : next);
                },
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          if (_loading && _items.isEmpty)
            const Center(child: CircularProgressIndicator())
          else if (_failed && _items.isEmpty)
            _ProfileRetry(
              label: 'Could not load reviews',
              onRetry: () => _loadPage(1, reset: true),
            )
          else if (_items.isEmpty)
            const _EmptyPlaceholder(
              title: 'No reviews yet',
              message: 'Published AniList reviews will appear here.',
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ResponsiveGrid(
                  itemCount: _items.length,
                  minItemWidth: 270,
                  maxColumns: 3,
                  childAspectRatio: 1.35,
                  itemBuilder: (BuildContext context, int index) =>
                      _ReviewTile(item: _items[index]),
                ),
                const SizedBox(height: AppSpacing.lg),
                Center(
                  child: _loading
                      ? const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 3),
                        )
                      : _failed
                      ? _ProfileRetry(
                          label: 'Could not load reviews',
                          onRetry: () => _loadPage(_currentPage + 1),
                        )
                      : _hasMore
                      ? OutlinedButton.icon(
                          onPressed: () => _loadPage(_currentPage + 1),
                          icon: const Icon(Icons.expand_more_rounded),
                          label: Text(context.t('Load more')),
                        )
                      : Text(
                          context.t('All caught up'),
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                ),
                const SizedBox(height: AppSpacing.lg),
              ],
            ),
        ],
      ),
    );
  }
}

class ProfileAniListSettingsPage extends ConsumerStatefulWidget {
  const ProfileAniListSettingsPage({super.key});

  @override
  ConsumerState<ProfileAniListSettingsPage> createState() =>
      _ProfileAniListSettingsPageState();
}

class _ProfileAniListSettingsPageState
    extends ConsumerState<ProfileAniListSettingsPage> {
  static const List<({String label, int value})> _mergeTimeOptions =
      <({String label, int value})>[
        (label: 'Never', value: 0),
        (label: '30 Minutes', value: 30),
        (label: '1 Hour', value: 60),
        (label: '2 Hours', value: 120),
        (label: '3 Hours', value: 180),
        (label: '6 Hours', value: 360),
        (label: '12 Hours', value: 720),
        (label: '1 Day', value: 1440),
        (label: '2 Days', value: 2880),
        (label: '3 Days', value: 4320),
        (label: '1 Week', value: 10080),
        (label: '2 Weeks', value: 20160),
        (label: 'Always', value: 29160),
      ];

  static const List<({String label, String value})> _titleLanguages =
      <({String label, String value})>[
        (label: 'Romaji', value: 'ROMAJI'),
        (label: 'English', value: 'ENGLISH'),
        (label: 'Native', value: 'NATIVE'),
        (label: 'Russian (Shikimori)', value: 'RUSSIAN'),
      ];

  static const List<({String label, String value})> _staffNames =
      <({String label, String value})>[
        (label: 'Romaji, Western Order', value: 'ROMAJI_WESTERN'),
        (label: 'Romaji', value: 'ROMAJI'),
        (label: 'Native', value: 'NATIVE'),
      ];

  static const List<({String label, String value})> _scoreFormats =
      <({String label, String value})>[
        (label: '100-point', value: 'POINT_100'),
        (label: '10-point decimal', value: 'POINT_10_DECIMAL'),
        (label: '10-point', value: 'POINT_10'),
        (label: '5-star', value: 'POINT_5'),
        (label: '3-point', value: 'POINT_3'),
      ];

  static const List<({String label, String value})> _rowOrders =
      <({String label, String value})>[
        (label: 'Title', value: 'title'),
        (label: 'Score', value: 'score'),
        (label: 'Last Updated', value: 'updatedAt'),
        (label: 'Last Added', value: 'id'),
      ];

  final List<TextEditingController> _advancedScoreControllers =
      List<TextEditingController>.generate(5, (_) => TextEditingController());

  AniListUserSettings? _draft;
  Timer? _saveDebounce;
  AniListUserSettings? _hydrated;
  int? _viewer;
  int _savesInFlight = 0;

  @override
  void dispose() {
    _saveDebounce?.cancel();
    for (final TextEditingController controller in _advancedScoreControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SettingsState settings = ref.watch(settingsProvider);
    if (!settings.hasAniListSession) {
      return const _SignedOutProfilePage(title: 'AniList Settings');
    }

    final AsyncValue<AniListUserSettings> asyncSettings = ref.watch(
      aniListUserSettingsProvider,
    );
    final PlayerSettings playerSettings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();

    if (_viewer != settings.anilistViewerId) {
      _saveDebounce?.cancel();
      _viewer = settings.anilistViewerId;
      _hydrated = _draft = null;
    }
    // Follow changes restored by MiruShin ID without overwriting edits
    // that are still being typed or saved.
    final current = asyncSettings.asData?.value;
    if (current != null &&
        !identical(_hydrated, current) &&
        _saveDebounce?.isActive != true &&
        _savesInFlight == 0) {
      _hydrate(current);
    }

    return _ProfileSubpage(
      title: 'AniList Settings',
      subtitle:
          'AnimeShin content preferences, plus MiruShin auto-sync and library defaults.',
      child: asyncSettings.when(
        data: (AniListUserSettings value) {
          final AniListUserSettings draft = _draft ?? value;
          final String titleLanguageValue = _optionValue(
            draft.titleLanguage,
            _titleLanguages,
            fallback: 'ROMAJI',
          );
          final String staffNameValue = _optionValue(
            draft.staffNameLanguage,
            _staffNames,
            fallback: 'ROMAJI_WESTERN',
          );
          final int activityMergeValue = _intOptionValue(
            draft.activityMergeTime,
            _mergeTimeOptions,
            fallback: 720,
          );
          final String scoreFormatValue = _optionValue(
            draft.scoreFormat,
            _scoreFormats,
            fallback: 'POINT_10_DECIMAL',
          );
          final String rowOrderValue = _optionValue(
            draft.rowOrder,
            _rowOrders,
            fallback: 'title',
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SettingsSection(
                title: 'Media',
                icon: Icons.movie_filter_rounded,
                children: <Widget>[
                  SettingsRow(
                    title: 'Title language',
                    subtitle:
                        'Controls AniList media title display throughout the app.',
                    trailing: DropdownButton<String>(
                      value: titleLanguageValue,
                      items: _titleLanguages
                          .map(
                            (({String label, String value}) item) =>
                                DropdownMenuItem<String>(
                                  value: item.value,
                                  child: Text(context.t(item.label)),
                                ),
                          )
                          .toList(growable: false),
                      onChanged: (String? value) {
                        if (value == null) return;
                        _updateDraft(draft.copyWith(titleLanguage: value));
                      },
                    ),
                  ),
                  SettingsRow(
                    title: 'Character & Staff Names',
                    trailing: DropdownButton<String>(
                      value: staffNameValue,
                      items: _staffNames
                          .map(
                            (({String label, String value}) item) =>
                                DropdownMenuItem<String>(
                                  value: item.value,
                                  child: Text(context.t(item.label)),
                                ),
                          )
                          .toList(growable: false),
                      onChanged: (String? value) {
                        if (value == null) return;
                        _updateDraft(draft.copyWith(staffNameLanguage: value));
                      },
                    ),
                  ),
                  SettingsRow(
                    title: 'Activity Merge Time',
                    trailing: DropdownButton<int>(
                      value: activityMergeValue,
                      items: _mergeTimeOptions
                          .map(
                            (({String label, int value}) item) =>
                                DropdownMenuItem<int>(
                                  value: item.value,
                                  child: Text(context.t(item.label)),
                                ),
                          )
                          .toList(growable: false),
                      onChanged: (int? value) {
                        if (value == null) return;
                        _updateDraft(draft.copyWith(activityMergeTime: value));
                      },
                    ),
                  ),
                  SettingsRow(
                    title: '18+ Content',
                    trailing: CompactSwitch(
                      value:
                          draft.displayAdultContent &&
                          ref
                              .watch(metadataContentPolicyProvider)
                              .allowsAniListAdultPreference,
                      onChanged:
                          ref
                              .watch(metadataContentPolicyProvider)
                              .allowsAniListAdultPreference
                          ? (bool value) => _updateDraft(
                              draft.copyWith(displayAdultContent: value),
                            )
                          : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              SettingsSection(
                title: 'Notifications',
                icon: Icons.notifications_outlined,
                children: <Widget>[
                  SettingsRow(
                    title: 'Airing Anime Notifications',
                    trailing: CompactSwitch(
                      value: draft.airingNotifications,
                      onChanged: (bool value) {
                        _updateDraft(
                          draft.copyWith(airingNotifications: value),
                        );
                      },
                    ),
                  ),
                  SettingsRow(
                    title: 'Airing Notification Scope',
                    fullWidthTrailing: true,
                    trailing: Align(
                      alignment: Alignment.centerLeft,
                      child: SegmentedButton<AiringNotificationScope>(
                        showSelectedIcon: false,
                        segments: AiringNotificationScope.values
                            .map(
                              (AiringNotificationScope scope) =>
                                  ButtonSegment<AiringNotificationScope>(
                                    value: scope,
                                    icon: Icon(switch (scope) {
                                      AiringNotificationScope.all =>
                                        Icons.select_all_rounded,
                                      AiringNotificationScope
                                          .watchingAndRewatching =>
                                        Icons.play_circle_outline_rounded,
                                    }),
                                    label: Text(context.t(scope.labelKey)),
                                  ),
                            )
                            .toList(growable: false),
                        selected: <AiringNotificationScope>{
                          draft.airingNotificationScope,
                        },
                        onSelectionChanged:
                            (Set<AiringNotificationScope> values) {
                              final AiringNotificationScope value =
                                  values.first;
                              _updateDraft(
                                draft.copyWith(airingNotificationScope: value),
                              );
                            },
                      ),
                    ),
                  ),
                  deviceAlertSettings(),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              SettingsSection(
                title: 'Lists',
                icon: Icons.list_alt_rounded,
                children: <Widget>[
                  SettingsRow(
                    title: 'Scoring System',
                    trailing: DropdownButton<String>(
                      value: scoreFormatValue,
                      items: _scoreFormats
                          .map(
                            (({String label, String value}) item) =>
                                DropdownMenuItem<String>(
                                  value: item.value,
                                  child: Text(context.t(item.label)),
                                ),
                          )
                          .toList(growable: false),
                      onChanged: (String? value) {
                        if (value == null) return;
                        _updateDraft(draft.copyWith(scoreFormat: value));
                      },
                    ),
                  ),
                  SettingsRow(
                    title: 'Default Site List Sort',
                    trailing: DropdownButton<String>(
                      value: rowOrderValue,
                      items: _rowOrders
                          .map(
                            (({String label, String value}) item) =>
                                DropdownMenuItem<String>(
                                  value: item.value,
                                  child: Text(context.t(item.label)),
                                ),
                          )
                          .toList(growable: false),
                      onChanged: (String? value) {
                        if (value == null) return;
                        _updateDraft(draft.copyWith(rowOrder: value));
                      },
                    ),
                  ),
                  SettingsRow(
                    title: 'Split Completed Anime',
                    trailing: Checkbox(
                      value: draft.splitCompletedAnime,
                      onChanged: (bool? value) {
                        if (value == null) return;
                        _updateDraft(
                          draft.copyWith(splitCompletedAnime: value),
                        );
                      },
                    ),
                  ),
                  SettingsRow(
                    title: 'Split Completed Manga',
                    trailing: Checkbox(
                      value: draft.splitCompletedManga,
                      onChanged: (bool? value) {
                        if (value == null) return;
                        _updateDraft(
                          draft.copyWith(splitCompletedManga: value),
                        );
                      },
                    ),
                  ),
                  SettingsRow(
                    title: 'Advanced Scoring',
                    trailing: CompactSwitch(
                      value: draft.advancedScoringEnabled,
                      onChanged: (bool value) {
                        _updateDraft(
                          draft.copyWith(advancedScoringEnabled: value),
                        );
                      },
                    ),
                  ),
                  if (draft.advancedScoringEnabled)
                    SettingsRow(
                      title: 'Advanced Score Labels',
                      subtitle:
                          'These labels are saved back to AniList for advanced score slots.',
                      fullWidthTrailing: true,
                      trailing: Column(
                        children: List<Widget>.generate(
                          _advancedScoreControllers.length,
                          (int index) => Padding(
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.sm,
                            ),
                            child: TvTextFieldFocus(
                              child: TextField(
                                controller: _advancedScoreControllers[index],
                                decoration: InputDecoration(
                                  labelText: context.tf(
                                    'Label {number}',
                                    <String, Object?>{'number': index + 1},
                                  ),
                                ),
                                onChanged: (_) =>
                                    _syncAdvancedScoresFromFields(save: true),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              SettingsSection(
                title: 'Social',
                icon: Icons.groups_rounded,
                children: <Widget>[
                  for (final AniListListStatus status
                      in AniListListStatus.values)
                    SettingsRow(
                      title: _createActivitiesTitle(context, status),
                      trailing: CompactSwitch(
                        value:
                            !(draft.disabledListActivity[status.graphQlValue] ??
                                false),
                        onChanged: (bool value) {
                          final Map<String, bool> updated =
                              Map<String, bool>.from(
                                draft.disabledListActivity,
                              );
                          updated[status.graphQlValue] = !value;
                          _updateDraft(
                            draft.copyWith(disabledListActivity: updated),
                          );
                        },
                      ),
                    ),
                  SettingsRow(
                    title: 'Limit Messages',
                    subtitle: 'Only users you follow can message you.',
                    trailing: CompactSwitch(
                      value: draft.restrictMessagesToFollowing,
                      onChanged: (bool value) {
                        _updateDraft(
                          draft.copyWith(restrictMessagesToFollowing: value),
                        );
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              SettingsSection(
                title: 'MiruShin',
                icon: Icons.tune_rounded,
                children: <Widget>[
                  SettingsRow(
                    title: context.t('Auto Progress'),
                    subtitle: context.t(
                      'At 85%, mark an episode watched or a chapter read and sync with connected trackers.',
                    ),
                    trailing: CompactSwitch(
                      value: playerSettings.autoAnilistSync,
                      onChanged: (bool value) {
                        unawaited(
                          ref
                              .read(playerSettingsProvider.notifier)
                              .setAutoAnilistSync(value),
                        );
                      },
                    ),
                  ),
                  SettingsRow(
                    title: context.t('Default Library page'),
                    subtitle: context.t(
                      'Opened first when that AniList folder has entries.',
                    ),
                    trailing: DropdownButton<AniListLibraryDefaultPage>(
                      value: settings.anilistLibraryDefaultPage,
                      items: AniListLibraryDefaultPage.values
                          .map(
                            (AniListLibraryDefaultPage page) =>
                                DropdownMenuItem<AniListLibraryDefaultPage>(
                                  value: page,
                                  child: Text(context.t(page.labelKey)),
                                ),
                          )
                          .toList(growable: false),
                      onChanged: (AniListLibraryDefaultPage? value) {
                        if (value == null) return;
                        ref
                            .read(settingsProvider.notifier)
                            .setAniListLibraryDefaultPage(value);
                      },
                    ),
                  ),
                ],
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (Object error, StackTrace stackTrace) =>
            _ErrorPlaceholder(message: error.toString()),
      ),
    );
  }

  void _hydrate(AniListUserSettings settings) {
    _hydrated = _draft = settings;
    final List<String> scores = settings.advancedScores;
    for (int index = 0; index < _advancedScoreControllers.length; index += 1) {
      _advancedScoreControllers[index].text = index < scores.length
          ? scores[index]
          : '';
    }
  }

  String _optionValue(
    String value,
    List<({String label, String value})> options, {
    required String fallback,
  }) {
    return options.any((({String label, String value}) option) {
          return option.value == value;
        })
        ? value
        : fallback;
  }

  int _intOptionValue(
    int value,
    List<({String label, int value})> options, {
    required int fallback,
  }) {
    return options.any((({String label, int value}) option) {
          return option.value == value;
        })
        ? value
        : fallback;
  }

  void _updateDraft(AniListUserSettings next) {
    setState(() => _draft = next);
    _scheduleSave();
  }

  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 650), () {
      unawaited(_save());
    });
  }

  void _syncAdvancedScoresFromFields({bool save = false}) {
    if (_draft == null) return;
    final List<String> labels = _advancedScoreControllers
        .map((TextEditingController controller) => controller.text.trim())
        .where((String label) => label.isNotEmpty)
        .toList(growable: false);
    _draft = _draft!.copyWith(advancedScores: labels);
    if (save) {
      _scheduleSave();
    }
  }

  Future<void> _save() async {
    if (_draft == null) return;
    _syncAdvancedScoresFromFields();
    final AniListUserSettings draft = _draft!;
    final AniListUserSettings? previous = ref
        .read(aniListUserSettingsProvider)
        .maybeWhen(
          data: (AniListUserSettings value) => value,
          orElse: () => null,
        );
    final bool notificationScheduleChanged = _airingNotificationScheduleChanged(
      previous,
      draft,
    );
    final viewer = _viewer;
    _savesInFlight++;
    try {
      final AniListUserSettings saved = await ref
          .read(aniListUserSettingsProvider.notifier)
          .save(draft);
      if (!mounted || _viewer != viewer) return;
      if (identical(_draft, draft)) _draft = saved;
      await _invalidateAniListScope(ref);
      if (notificationScheduleChanged) {
        await _resyncAiringNotifications(saved);
      }
    } catch (_) {
      if (!mounted || _viewer != viewer) return;
      if (notificationScheduleChanged) {
        invalidateAniListLibraryProviders(ref.invalidate);
        try {
          await _resyncAiringNotifications(draft);
        } catch (_) {
          // The next library refresh will retry notification scheduling.
        }
      }
    } finally {
      _savesInFlight--;
      if (mounted) setState(() {});
    }
  }

  bool _airingNotificationScheduleChanged(
    AniListUserSettings? previous,
    AniListUserSettings next,
  ) {
    if (previous == null) return next.airingNotifications;
    return previous.airingNotifications != next.airingNotifications ||
        previous.airingNotificationScope != next.airingNotificationScope ||
        previous.titleLanguage != next.titleLanguage;
  }

  Future<void> _resyncAiringNotifications(AniListUserSettings settings) async {
    if (!settings.airingNotifications) return;
    if (settings.titleLanguage == 'RUSSIAN') {
      await ref.read(anilistAnimeRussianListProvider.future);
      return;
    }
    await ref.read(anilistAnimeListProvider.future);
  }
}

class _ProfileSubpage extends StatelessWidget {
  const _ProfileSubpage({
    required this.title,
    required this.subtitle,
    required this.child,
    this.backTo = AppRoutes.profile,
  });

  final String title;
  final String subtitle;
  final Widget child;
  final String backTo;

  @override
  Widget build(BuildContext context) {
    return AdaptivePage(
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _ProfileBackHeader(
              title: title,
              subtitle: subtitle,
              backTo: backTo,
            ),
            const SizedBox(height: AppSpacing.xl),
            child,
          ],
        ),
      ),
    );
  }
}

class _ProfileBackHeader extends StatelessWidget {
  const _ProfileBackHeader({
    required this.title,
    required this.subtitle,
    this.backTo = AppRoutes.profile,
  });

  final String title;
  final String subtitle;
  final String backTo;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        PageBackButton(onPressed: () => goBackOrGo(context, backTo)),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: SectionHeader(
            title: context.t(title),
            subtitle: context.t(subtitle),
          ),
        ),
      ],
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: Theme.of(
          context,
        ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: AppRadius.all(AppRadius.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 14, color: AppColors.textMuted),
          const SizedBox(width: AppSpacing.xs),
          AppText(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _ActivityFeedSliver extends StatelessWidget {
  const _ActivityFeedSliver({
    required this.items,
    required this.loading,
    required this.hasMore,
    this.error,
  });

  final List<AniListActivity> items;
  final bool loading;
  final bool hasMore;
  final Object? error;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return SliverToBoxAdapter(
        child: loading
            ? const Center(child: CircularProgressIndicator())
            : error != null
            ? _ErrorPlaceholder(message: error.toString())
            : const _EmptyPlaceholder(
                title: 'Nothing here yet',
                message:
                    'AniList activity will appear here once something is posted or tracked.',
              ),
      );
    }
    return SliverList.builder(
      itemCount: items.length + 1,
      itemBuilder: (context, index) {
        if (index < items.length) {
          final item = items[index];
          return Padding(
            key: ValueKey(item.id),
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: _ActivityTile(item: item),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(
            top: AppSpacing.sm,
            bottom: AppSpacing.lg,
          ),
          child: Center(
            child: loading
                ? const SizedBox.square(
                    dimension: 28,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                : hasMore
                ? const SizedBox(height: 28)
                : Text(
                    context.t('All caught up'),
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
          ),
        );
      },
    );
  }
}

String _activityStatus(BuildContext context, AniListActivity item) {
  final status = item.statusLabel?.trim() ?? '';
  final key = switch (status.toLowerCase()) {
    'watched episode' => 'Watched episode',
    'rewatched episode' => 'Rewatched episode',
    'read chapter' => 'Read chapter',
    'reread chapter' => 'Reread chapter',
    'plans to watch' => 'Plans to watch',
    'plans to read' => 'Plans to read',
    'paused watching' => 'Paused watching',
    'paused reading' => 'Paused reading',
    'dropped' => 'Dropped',
    'completed' => 'Completed',
    _ => mediaStatusOrFallback(status),
  };
  final progress = item.progressLabel?.trim() ?? '';
  return [
    if (key.isNotEmpty) context.t(key),
    if (progress.isNotEmpty) progress,
  ].join(' ');
}

class _SocialSection extends StatelessWidget {
  const _SocialSection({
    required this.title,
    required this.items,
    required this.loading,
    required this.hasMore,
    required this.onLoadMore,
    super.key,
  });

  final String title;
  final List<AniListUserSnippet> items;
  final bool loading;
  final bool hasMore;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(title: title),
        if (loading && items.isEmpty)
          const Center(child: CircularProgressIndicator())
        else if (items.isEmpty)
          Text(
            _emptyKindMessage(context, title),
            style: Theme.of(context).textTheme.bodyMedium,
          )
        else
          Column(
            children: <Widget>[
              ...items.map(
                (AniListUserSnippet user) => Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: _SocialUserTile(user: user),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Center(
                child: loading
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 3),
                      )
                    : hasMore
                    ? OutlinedButton.icon(
                        onPressed: onLoadMore,
                        icon: const Icon(Icons.expand_more_rounded),
                        label: Text(context.t('Load more')),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
      ],
    );
  }
}

class _SocialUserTile extends StatelessWidget {
  const _SocialUserTile({required this.user});

  final AniListUserSnippet user;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      onTap: () => context.push(AppRoutes.profileUserPath(user.id)),
      child: Row(
        children: <Widget>[
          CircleAvatar(
            backgroundImage: user.avatarUrl == null
                ? null
                : CachedNetworkImageProvider(user.avatarUrl!),
            child: user.avatarUrl == null
                ? const Icon(Icons.person_rounded)
                : null,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: AppText(
              user.name,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
    );
  }
}

class _ForumThreadSection extends StatelessWidget {
  const _ForumThreadSection({
    required this.items,
    required this.loading,
    required this.hasMore,
    required this.onLoadMore,
    super.key,
  });

  final List<AniListForumThread> items;
  final bool loading;
  final bool hasMore;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (loading && items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (items.isEmpty) {
      return const _EmptyPlaceholder(
        title: 'No threads yet',
        message: 'AniList forum threads from this user will appear here.',
      );
    }
    return Column(
      children: <Widget>[
        ...items.map(
          (AniListForumThread thread) => Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: _ForumThreadTile(thread: thread),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Center(
          child: loading
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 3),
                )
              : hasMore
              ? OutlinedButton.icon(
                  onPressed: onLoadMore,
                  icon: const Icon(Icons.expand_more_rounded),
                  label: Text(context.t('Load more')),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

class _ForumThreadTile extends StatelessWidget {
  const _ForumThreadTile({required this.thread});

  final AniListForumThread thread;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      onTap: thread.siteUrl == null || thread.siteUrl!.isEmpty
          ? null
          : () => _openExternal(thread.siteUrl!),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  thread.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (thread.isSticky) const Icon(Icons.push_pin_outlined),
              if (thread.isLocked) const Icon(Icons.lock_outline_rounded),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              _MetricPill(
                icon: Icons.chat_bubble_outline_rounded,
                label: '${thread.replyCount}',
              ),
              _MetricPill(
                icon: Icons.favorite_outline_rounded,
                label: '${thread.likeCount}',
              ),
              _MetricPill(
                icon: Icons.visibility_outlined,
                label: '${thread.viewCount}',
              ),
              if (thread.repliedAt != null)
                _MetricPill(
                  icon: Icons.schedule_rounded,
                  label: _formatShortDate(thread.repliedAt!),
                ),
            ],
          ),
          if (thread.categories.isNotEmpty ||
              thread.mediaCategories.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              <String>[
                ...thread.categories,
                ...thread.mediaCategories,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppColors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _ForumCommentSection extends StatelessWidget {
  const _ForumCommentSection({
    required this.items,
    required this.loading,
    required this.hasMore,
    required this.onLoadMore,
    super.key,
  });

  final List<AniListForumComment> items;
  final bool loading;
  final bool hasMore;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (loading && items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (items.isEmpty) {
      return const _EmptyPlaceholder(
        title: 'No comments yet',
        message: 'AniList forum comments from this user will appear here.',
      );
    }
    return Column(
      children: <Widget>[
        ...items.map(
          (AniListForumComment comment) => Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: _ForumCommentTile(comment: comment),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Center(
          child: loading
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 3),
                )
              : hasMore
              ? OutlinedButton.icon(
                  onPressed: onLoadMore,
                  icon: const Icon(Icons.expand_more_rounded),
                  label: Text(context.t('Load more')),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

class _ForumCommentTile extends StatelessWidget {
  const _ForumCommentTile({required this.comment});

  final AniListForumComment comment;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      onTap: comment.siteUrl == null || comment.siteUrl!.isEmpty
          ? null
          : () => _openExternal(comment.siteUrl!),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            comment.threadTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (comment.comment.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            ExpandableAniListText(text: comment.comment, maxLines: 4),
          ],
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            children: <Widget>[
              _MetricPill(
                icon: Icons.favorite_outline_rounded,
                label: '${comment.likeCount}',
              ),
              if (comment.createdAt != null)
                _MetricPill(
                  icon: Icons.schedule_rounded,
                  label: _formatShortDate(comment.createdAt!),
                ),
              if (comment.isLocked)
                _MetricPill(
                  icon: Icons.lock_outline_rounded,
                  label: context.t('Locked'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReviewTile extends StatelessWidget {
  const _ReviewTile({required this.item});

  final AniListReviewItem item;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: EdgeInsets.zero,
      onTap: item.siteUrl == null || item.siteUrl!.isEmpty
          ? null
          : () => _openExternal(item.siteUrl!),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (item.bannerUrl != null && item.bannerUrl!.isNotEmpty)
            Expanded(
              flex: 2,
              child: ClipRRect(
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(AppRadius.lg),
                ),
                child: Image(
                  image: CachedNetworkImageProvider(item.bannerUrl!),
                  fit: BoxFit.cover,
                ),
              ),
            ),
          Expanded(
            flex: 3,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    _reviewTitle(context, item.mediaTitle),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      item.summary,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                  Row(
                    children: <Widget>[
                      const Icon(Icons.thumb_up_outlined, size: 16),
                      const SizedBox(width: AppSpacing.xs),
                      Text('${item.rating}/${item.ratingAmount}'),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: InkWell(
                            onTap: item.userId > 0
                                ? () => context.push(
                                    AppRoutes.profileUserPath(item.userId),
                                  )
                                : null,
                            child: Text(
                              item.userName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: AppColors.textMuted),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SignedOutProfilePage extends StatelessWidget {
  const _SignedOutProfilePage({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return _ProfileSubpage(
      title: title,
      subtitle: context.t('Sign in to AniList to use this profile section.'),
      child: const _SignedOutBody(),
    );
  }
}

class _SignedOutBody extends StatelessWidget {
  const _SignedOutBody();

  @override
  Widget build(BuildContext context) {
    return _EmptyPlaceholder(
      title: 'AniList not connected',
      message: 'This page becomes available after you sign in to AniList.',
    );
  }
}

class _EmptyPlaceholder extends StatelessWidget {
  const _EmptyPlaceholder({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return NeutralPlaceholder(
      title: title,
      message: message,
      icon: Icons.inbox_outlined,
      height: 260,
    );
  }
}

class _ErrorPlaceholder extends StatelessWidget {
  const _ErrorPlaceholder({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return NeutralPlaceholder(
      title: 'Something went wrong',
      message: message,
      icon: Icons.error_outline_rounded,
      height: 260,
    );
  }
}

String _emptyKindMessage(BuildContext context, String label) {
  final String translated = context.t(label).toLowerCase();
  return switch (Localizations.localeOf(context).languageCode) {
    'ru' => '$translated пока нет.',
    'ja' => '$translatedはまだありません。',
    _ => 'No $translated yet.',
  };
}

String _reviewTitle(BuildContext context, String mediaTitle) {
  return switch (Localizations.localeOf(context).languageCode) {
    'ru' => 'Обзор: $mediaTitle',
    'ja' => '$mediaTitle のレビュー',
    _ => 'Review of $mediaTitle',
  };
}

String _createActivitiesTitle(BuildContext context, AniListListStatus status) {
  final String label = context.t(status.label);
  return switch (Localizations.localeOf(context).languageCode) {
    'ru' => 'Создавать активности: $label',
    'ja' => '$labelのアクティビティを作成',
    _ => 'Create $label Activities',
  };
}

Future<void> _openExternal(String rawUrl) async {
  final Uri uri = Uri.parse(rawUrl);
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

String _formatShortDate(DateTime value) {
  return '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
}

Future<bool> _showStatusComposer(BuildContext context, WidgetRef ref) async {
  final text = await showDialog<String>(
    context: context,
    builder: (_) => const _ActivityComposer(),
  );
  if (text == null || !context.mounted) return false;
  try {
    await ref.read(aniListProfileClientProvider).saveTextActivity(text: text);
    return true;
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tf('Failed to post: {error}', {'error': error}),
          ),
        ),
      );
    }
    return false;
  }
}

class _ActivityComposer extends StatefulWidget {
  const _ActivityComposer();

  @override
  State<_ActivityComposer> createState() => _ActivityComposerState();
}

class _ActivityComposerState extends State<_ActivityComposer> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.t('New Post')),
      content: TextField(
        controller: _controller,
        minLines: 3,
        maxLines: 8,
        autofocus: true,
        decoration: InputDecoration(
          hintText: context.t('Share an AniList status update...'),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Cancel')),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) {
            final text = value.text.trim();
            return FilledButton(
              onPressed: text.isEmpty
                  ? null
                  : () => Navigator.of(context).pop(text),
              child: Text(context.t('Post')),
            );
          },
        ),
      ],
    );
  }
}

Future<void> _invalidateAniListScope(
  WidgetRef ref, {
  bool clearMetadataCache = true,
}) async {
  if (clearMetadataCache) {
    await ref.read(metadataCacheStoreProvider).removeByPrefix('anilist');
  }
  ref.invalidate(aniListViewerProfileProvider);
  invalidateAniListLibraryProviders(ref.invalidate);
  ref.invalidate(activeCatalogRepositoryProvider);
  ref.invalidate(boardRailsProvider);
  ref.invalidate(discoveryMetadataProvider);
  ref.invalidate(mediaDetailsProvider);
}
