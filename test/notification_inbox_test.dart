import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/widgets/poster_image.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/notifications/inbox_alert_settings.dart';
import 'package:mirushin/features/notifications/inbox_event.dart';
import 'package:mirushin/features/notifications/native_inbox_alerts.dart';
import 'package:mirushin/features/profile/presentation/notification_inbox.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _Batch = ({List<Map<String, dynamic>> items, bool more});

class _InboxClient extends AniListApiClient {
  _InboxClient(this.fetch, {this.unread = 0});

  final Future<_Batch> Function(int page) fetch;
  final requests = <int>[];
  final resetRequests = <int>[];
  int unread;

  @override
  Future<int> unreadNotifications() async => unread;

  @override
  Future<_Batch> notifications(int page, {bool markRead = false}) {
    requests.add(page);
    if (markRead) {
      resetRequests.add(page);
      unread = 0;
    }
    return fetch(page);
  }
}

class _Connected extends SettingsController {
  _Connected(this.accountId);

  final int accountId;
  @override
  SettingsState build() => SettingsState(
    anilistAccessToken: 'test-token',
    anilistViewerId: accountId,
    anilistExpiresAt: DateTime.utc(2100),
  );
}

Map<String, dynamic> _mediaNotification(
  int id, {
  String? title,
  String? poster,
}) => {
  'id': id,
  'type': 'AIRING',
  'episode': id,
  'createdAt': 1796328000,
  'media': {
    'id': id,
    'type': 'ANIME',
    'title': {'userPreferred': title ?? 'Series $id'},
    if (poster != null) 'coverImage': {'large': poster},
  },
};

Future<void> _pumpInbox(
  WidgetTester tester,
  _InboxClient client, {
  int accountId = 1,
  bool showBadge = false,
}) async {
  tester.view.physicalSize = const Size(360, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsProvider.overrideWith(() => _Connected(accountId)),
        anilistApiClientProvider.overrideWithValue(client),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [AppLocalizations.delegate],
        theme: EditorialTheme.fromLegacy(AppTheme.dark()),
        home: Scaffold(
          appBar: showBadge ? AppBar(actions: const [InboxButton()]) : null,
          body: const NotificationInbox(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

ScrollableState _scrollState(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable).first);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Map<String, dynamic> related(int id) => {
    ..._mediaNotification(id),
    'type': 'RELATED_MEDIA_ADDITION',
    'media': {
      'id': id,
      'type': 'MANGA',
      'title': {'userPreferred': 'Manga $id'},
    },
  };

  testWidgets(
    'media, event and unread filters preserve the original unread prefix',
    (tester) async {
      final client = _InboxClient(
        (page) async => (
          items: [_mediaNotification(1), related(2), related(3)],
          more: false,
        ),
        unread: 2,
      );
      await _pumpInbox(tester, client);
      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();
      expect(find.text('Series 1'), findsNothing);
      expect(find.byTooltip('Mark as read in MiruShin'), findsOneWidget);
      await tester.tap(find.text('All events'));
      await tester.pumpAndSettle();
      expect(find.text('Episode aired'), findsNothing);
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<String>,
          'Related title added',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(find.text('Manga 2'), findsOneWidget);
      expect(find.text('Manga 3'), findsNothing);
      await tester.tap(find.byTooltip('Mark as read in MiruShin'));
      await tester.pumpAndSettle();
      expect(find.text('No matching notifications'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear filters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All events'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Episode aired'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Series 1'), findsOneWidget);
      expect(find.text('Manga 2'), findsNothing);
      expect(client.resetRequests, isEmpty);
    },
  );

  testWidgets(
    'unread filter fills the list after marking the last visible result',
    (tester) async {
      final client = _InboxClient(
        (page) async => page == 1
            ? (items: List.generate(25, _mediaNotification), more: true)
            : (items: [related(26)], more: false),
        unread: 26,
      );
      await _pumpInbox(tester, client);
      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(client.requests, [1]);
      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();
      expect(find.text('Manga 26'), findsOneWidget);
      await tester.tap(find.byTooltip('Mark as read in MiruShin'));
      await tester.pumpAndSettle();
      expect(find.text('No matching notifications'), findsOneWidget);
      expect(client.resetRequests, isEmpty);
    },
  );

  testWidgets(
    'a rare filter pauses automatic paging until the user continues',
    (tester) async {
      final client = _InboxClient(
        (page) async => page < 5
            ? (
                items: List.generate(
                  25,
                  (i) => _mediaNotification(page * 25 + i),
                ),
                more: true,
              )
            : (items: [related(200)], more: false),
      );
      await _pumpInbox(tester, client);
      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();
      expect(client.requests, [1, 2, 3, 4]);
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();
      expect(find.text('Manga 200'), findsOneWidget);
      expect(client.requests, [1, 2, 3, 4, 5]);
    },
  );

  testWidgets(
    'a sparse filter continues past a full page and survives refresh',
    (tester) async {
      final client = _InboxClient(
        (page) async => page == 1
            ? (items: List.generate(25, _mediaNotification), more: true)
            : (items: [related(27)], more: false),
      );
      await _pumpInbox(tester, client);
      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();
      expect(find.text('Manga 27'), findsOneWidget);
      expect(client.requests, [1, 2]);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
      await tester.pumpAndSettle();
      expect(client.requests, [1, 2, 1, 2]);
      expect(find.text('Manga 27'), findsOneWidget);
      expect(find.text('Series 1'), findsNothing);
    },
  );

  test(
    'local alerts exclude history, unknown, disabled and scheduled events',
    () {
      expect(
        recentInboxEvents(
          [
            related(1),
            _mediaNotification(2),
            {'type': 'ACTIVITY_REPLY', 'createdAt': 1},
            {'type': 'FOLLOWING', 'createdAt': 42},
            {'type': 'FUTURE_EVENT', 'createdAt': 42},
          ],
          {InboxEvent.airing, InboxEvent.related, InboxEvent.reply},
          1,
        ),
        {InboxEvent.related},
      );
    },
  );

  testWidgets('device alert settings apply only selected events', (
    tester,
  ) async {
    Set<InboxEvent>? saved;
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.fromLegacy(AppTheme.dark()),
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: InboxAlertSettings(
            selected: const {},
            web: true,
            onSave: (events) async {
              saved = events;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose events'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Related title added'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(saved, {InboxEvent.related});
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows artwork and retries appending at the end of the inbox', (
    tester,
  ) async {
    const poster = 'https://example.invalid/cover.jpg';
    const avatar = 'https://example.invalid/avatar.jpg';
    int nextAttempts = 0;
    final client = _InboxClient((page) async {
      if (page == 1) {
        return (
          items: [
            _mediaNotification(1, poster: poster),
            {
              'id': 2,
              'type': 'FOLLOWING',
              'user': {
                'id': 8,
                'name': 'New follower',
                'avatar': {'medium': avatar},
              },
            },
            for (var id = 3; id <= 16; id++) _mediaNotification(id),
          ],
          more: true,
        );
      }
      if (++nextAttempts == 1) throw StateError('temporary failure');
      return (
        items: [
          _mediaNotification(16, title: 'Duplicate notification'),
          _mediaNotification(17),
        ],
        more: false,
      );
    });
    await _pumpInbox(tester, client);

    expect(client.requests, [1]);
    expect(
      tester
          .widgetList<PosterImage>(find.byType(PosterImage))
          .map((image) => image.imageUrl),
      containsAll([poster, avatar]),
    );
    expect(find.byIcon(Icons.chevron_right_rounded), findsWidgets);

    final scroll = _scrollState(tester);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(client.requests, [1, 2]);
    expect(find.text('Series 16'), findsOneWidget);

    final retry = find.text('Retry');
    // Variable-height rows can change the estimated extent after the failed
    // request. Scroll to the new footer even when it hasn't been built yet.
    await tester.scrollUntilVisible(
      retry,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(client.requests, [1, 2, 2]);
    expect(find.text('Series 16'), findsOneWidget);
    expect(find.text('Duplicate notification'), findsNothing);
    expect(find.text('Series 17'), findsOneWidget);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(client.requests, [1, 2, 2]);
  });

  testWidgets(
    'a scrolled notification can be dismissed by dragging its heading',
    (tester) async {
      final client = _InboxClient(
        (_) async => (
          items: [
            {
              ..._mediaNotification(1, title: 'First anime'),
              'type': 'MEDIA_DATA_CHANGE',
              'reason': 'A long message. ' * 100,
            },
          ],
          more: false,
        ),
      );
      await _pumpInbox(tester, client);
      await tester.tap(find.text('First anime'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(568, 320);
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      final heading = find.descendant(
        of: sheet,
        matching: find.text('First anime'),
      );
      final scroll = find
          .descendant(of: sheet, matching: find.byType(Scrollable))
          .first;
      final before = tester.getCenter(heading);
      await tester.drag(scroll, const Offset(0, -124));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(scroll).position.pixels,
        greaterThan(0),
      );
      expect(tester.getCenter(heading), before);
      final drag = await tester.startGesture(before);
      await tester.pump(const Duration(milliseconds: 650));
      await drag.moveBy(const Offset(0, 25));
      await drag.moveBy(const Offset(0, 188));
      await drag.up();
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    },
  );

  testWidgets(
    'reads a single message, remembers it and keeps accounts separate',
    (tester) async {
      const reason =
          'The English title was corrected to match the official release.';
      final client = _InboxClient(
        (_) async => (
          items: [
            {
              ..._mediaNotification(1, title: 'First anime'),
              'type': 'MEDIA_DATA_CHANGE',
              'reason': reason,
            },
            _mediaNotification(2, title: 'Second anime'),
          ],
          more: false,
        ),
        unread: 2,
      );
      String badgeLabel() =>
          (tester.widget<Badge>(find.byType(Badge)).label! as Text).data!;
      await _pumpInbox(tester, client, showBadge: true);
      expect(badgeLabel(), '2');
      expect(find.byTooltip('Mark as read in MiruShin'), findsNWidgets(2));
      expect(find.text(reason), findsNothing);

      await tester.tap(find.text('First anime'));
      await tester.pumpAndSettle();
      expect(find.text(reason, findRichText: true), findsOneWidget);
      expect(find.text('Open title'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Mark as read in MiruShin'), findsOneWidget);
      expect(badgeLabel(), '1');
      expect(client.resetRequests, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await _pumpInbox(tester, client, showBadge: true);
      expect(find.byTooltip('Mark as read in MiruShin'), findsOneWidget);
      expect(badgeLabel(), '1');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await _pumpInbox(tester, client, accountId: 3);
      expect(find.byTooltip('Mark as read in MiruShin'), findsNWidgets(2));
      await tester.tap(find.byTooltip('Mark as read in MiruShin').last);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Mark as read in MiruShin'), findsOneWidget);
      expect(client.resetRequests, isEmpty);
      await tester.tap(find.text('Mark all as read on AniList'));
      await tester.pumpAndSettle();
      expect(client.resetRequests, [1]);
      expect(find.byTooltip('Mark as read in MiruShin'), findsNothing);
    },
  );

  testWidgets(
    'a single mark repairs invalid saved read state for that account',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'anilist.notificationReadIds.1': 'invalid saved value',
        'anilist.notificationReadIds.2': ['2'],
      });
      final client = _InboxClient(
        (_) async => (
          items: [_mediaNotification(1), _mediaNotification(2)],
          more: false,
        ),
        unread: 2,
      );
      await _pumpInbox(tester, client, showBadge: true);

      await tester.tap(find.byTooltip('Mark as read in MiruShin').first);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Mark as read in MiruShin'), findsOneWidget);
      final badge = tester.widget<Badge>(find.byType(Badge));
      expect((badge.label! as Text).data, '1');
      expect(client.resetRequests, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('anilist.notificationReadIds.1'), ['1']);
      expect(prefs.getStringList('anilist.notificationReadIds.2'), ['2']);
    },
  );

  testWidgets('pull to refresh works from an empty inbox', (tester) async {
    var filled = false;
    final client = _InboxClient(
      (_) async => (items: [if (filled) _mediaNotification(1)], more: false),
    );
    await _pumpInbox(tester, client);
    expect(find.text('No notifications'), findsOneWidget);

    filled = true;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(client.requests, [1, 1]);
    expect(find.text('Series 1'), findsOneWidget);
  });

  testWidgets('refresh discards a stale request for older notifications', (
    tester,
  ) async {
    final oldRequest = Completer<_Batch>();
    int refreshes = 0;
    final client = _InboxClient((page) async {
      if (page == 2) return oldRequest.future;
      return ++refreshes == 1
          ? (
              items: [for (var id = 1; id <= 16; id++) _mediaNotification(id)],
              more: true,
            )
          : (
              items: [_mediaNotification(20, title: 'Refreshed notification')],
              more: false,
            );
    });
    await _pumpInbox(tester, client);

    final scroll = _scrollState(tester);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(client.requests, [1, 2]);

    expect(find.byTooltip('Refresh'), findsNothing);
    scroll.position.jumpTo(0);
    await tester.pump();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(client.requests, [1, 2, 1]);
    expect(find.text('Refreshed notification'), findsOneWidget);
    oldRequest.complete((
      items: [_mediaNotification(19, title: 'Stale notification')],
      more: false,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Refreshed notification'), findsOneWidget);
    expect(find.text('Stale notification'), findsNothing);
  });
}
