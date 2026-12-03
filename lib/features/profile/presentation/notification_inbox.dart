import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/page_heading.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../settings/application/settings_state.dart';

final _count = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(anilistApiClientProvider).unreadNotifications(),
);
final _page = FutureProvider.autoDispose
    .family<({List<Map<String, dynamic>> items, bool more}), int>(
      (ref, page) => ref.watch(anilistApiClientProvider).notifications(page),
    );

class InboxButton extends ConsumerWidget {
  const InboxButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(_count).asData?.value ?? 0;
    return IconButton(
      tooltip: context.t('Notifications'),
      icon: Badge.count(
        count: count,
        isLabelVisible: count > 0,
        child: const Icon(Icons.notifications_outlined),
      ),
      onPressed: () => context.push(AppRoutes.notifications),
    );
  }
}

class NotificationInbox extends ConsumerStatefulWidget {
  const NotificationInbox({super.key});
  @override
  ConsumerState<NotificationInbox> createState() => _InboxState();
}

class _InboxState extends ConsumerState<NotificationInbox> {
  int page = 1;
  bool saving = false;
  @override
  Widget build(BuildContext context) {
    if (!ref.watch(settingsProvider.select((s) => s.hasAniListSession))) {
      return AdaptivePage(
        child: Center(child: Text(context.t('AniList not connected'))),
      );
    }
    final provider = _page(page);
    final data = ref.watch(provider);
    final unread = ref.watch(_count).asData?.value;
    return AdaptivePage(
      maxWidth: 840,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: BackButton(
              onPressed: () => goBackOrGo(context, AppRoutes.profile),
            ),
          ),
          PageHeading(
            context.t('Notifications'),
            action: IconButton(
              tooltip: context.t('Refresh'),
              icon: const Icon(Icons.refresh),
              onPressed: () {
                ref.invalidate(provider);
                ref.invalidate(_count);
              },
            ),
          ),
          if ((unread ?? 0) > 0)
            TextButton.icon(
              icon: const Icon(Icons.done_all),
              label: Text(context.t('Mark all as read')),
              onPressed: saving
                  ? null
                  : () async {
                      setState(() => saving = true);
                      try {
                        await ref
                            .read(anilistApiClientProvider)
                            .notifications(1, markRead: true);
                        if (mounted) ref.invalidate(_count);
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                context.t('Could not update notifications'),
                              ),
                            ),
                          );
                        }
                      } finally {
                        if (mounted) setState(() => saving = false);
                      }
                    },
            ),
          Expanded(
            child: data.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => Center(
                child: TextButton(
                  onPressed: () => ref.invalidate(provider),
                  child: Text(context.t('Retry')),
                ),
              ),
              data: (result) => result.items.isEmpty
                  ? Center(child: Text(context.t('No notifications')))
                  : ListView.separated(
                      key: ValueKey(page),
                      itemCount: result.items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (context, i) {
                        final n = result.items[i],
                            media = n['media'] as Map?,
                            user = n['user'] as Map?,
                            thread = n['thread'] as Map?;
                        final type = n['type'];
                        final heading = switch (type) {
                          'AIRING' => context.tf('Episode {n} aired', {
                            'n': n['episode'],
                          }),
                          'RELATED_MEDIA_ADDITION' => context.t(
                            'Related title added',
                          ),
                          'MEDIA_DATA_CHANGE' => context.t('Title updated'),
                          'MEDIA_MERGE' => context.t('Titles merged'),
                          'MEDIA_DELETION' => context.t('Title removed'),
                          _ => [
                            user?['name'],
                            n['context'] ??
                                type?.toString().toLowerCase().replaceAll(
                                  '_',
                                  ' ',
                                ),
                          ].whereType<String>().join(' ').trim(),
                        };
                        final details =
                            [
                                  (media?['title'] as Map?)?['userPreferred'],
                                  n['deletedMediaTitle'],
                                  ...(n['deletedMediaTitles'] as List? ?? []),
                                  n['reason'],
                                  n['submittedTitle'],
                                  thread?['title'],
                                ]
                                .whereType<String>()
                                .where((s) => s.isNotEmpty)
                                .join(' · ');
                        final timestamp = n['createdAt'] as int?;
                        return ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 4,
                          ),
                          title: Text(heading),
                          subtitle: Text(
                            [
                              if (details.isNotEmpty) details,
                              if (timestamp != null)
                                MaterialLocalizations.of(
                                  context,
                                ).formatMediumDate(
                                  DateTime.fromMillisecondsSinceEpoch(
                                    timestamp * 1000,
                                  ),
                                ),
                            ].join('\n'),
                          ),
                          onTap: () {
                            if (media?['id'] case final int id) {
                              context.push(
                                AppRoutes.mediaDetailsPath(
                                  media?['type'] == 'MANGA'
                                      ? 'anilist:manga:$id'
                                      : 'anilist:$id',
                                ),
                              );
                              return;
                            }
                            if (n['activityId'] case final int id) {
                              launchUrl(
                                Uri.https('anilist.co', '/activity/$id'),
                              );
                              return;
                            }
                            if (thread?['id'] case final int id) {
                              launchUrl(
                                Uri.https('anilist.co', '/forum/thread/$id'),
                              );
                              return;
                            }
                            if (user?['id'] case final int id) {
                              context.push(AppRoutes.profileUserPath(id));
                              return;
                            }
                            context.go(
                              type == 'MEDIA_DELETION'
                                  ? AppRoutes.library
                                  : AppRoutes.profile,
                            );
                          },
                        );
                      },
                    ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                tooltip: MaterialLocalizations.of(context).previousPageTooltip,
                onPressed: page > 1 ? () => setState(() => page--) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text('$page'),
              IconButton(
                tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                onPressed: data.asData?.value.more == true
                    ? () => setState(() => page++)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
