import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_qr.dart';
import 'package:mirushin/features/watch_party/presentation/join_room_screen.dart';
import 'package:mirushin/features/watch_party/presentation/watch_party_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

class _JoiningGuest extends WatchPartyController {
  int roomsCreated = 0;

  @override
  Future<void> createRoom() async {
    roomsCreated++;
    state = const WatchPartyRoomState(
      role: WatchPartyRole.host,
      status: WatchPartyConnectionStatus.signaling,
    );
  }

  @override
  WatchPartyRoomState build() => WatchPartyRoomState.idle;

  @override
  Future<void> joinRoom(String rawCode) async {
    state = WatchPartyRoomState(
      role: WatchPartyRole.guest,
      roomCode: rawCode,
      status: WatchPartyConnectionStatus.connecting,
    );
  }

  @override
  Future<void> joinInvite(WatchPartyInvite invite) => joinRoom(invite.roomId);

  void connect() =>
      state = state.copyWith(status: WatchPartyConnectionStatus.connected);

  void fail() => state = state.copyWith(
    status: WatchPartyConnectionStatus.error,
    lastError: 'Room not found or expired.',
  );
}

Future<_JoiningGuest> _open(WidgetTester tester, String location) async {
  final controller = _JoiningGuest();
  final router = buildAppRouter(location);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [watchPartyProvider.overrideWith(() => controller)],
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: const [LibraryTestLabels()],
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  return controller;
}

void main() {
  testWidgets('a restored host URL requires an explicit create action', (
    tester,
  ) async {
    final party = await _open(tester, AppRoutes.watchPartyCreate);
    expect(party.roomsCreated, 0);
    await tester.tap(find.widgetWithText(FilledButton, 'Create a room'));
    await tester.pump();
    expect(party.roomsCreated, 1);
  });

  testWidgets('the host shortcut starts exactly one room', (tester) async {
    final party = await _open(tester, AppRoutes.watchParty);
    await tester.tap(find.text('Create a room'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(party.roomsCreated, 1);
    expect(
      find.text('Share this code or QR with your friend.'),
      findsOneWidget,
    );
  });

  testWidgets('a direct invite opens the active party without a back stack', (
    tester,
  ) async {
    final guest = await _open(
      tester,
      '${AppRoutes.watchPartyJoin}?code=ABC123',
    );
    if (kIsWeb) {
      expect(find.text('Connecting…'), findsNothing);
      await tester.tap(find.text('Join'));
      await tester.pump();
    }
    expect(find.text('Connecting…'), findsOneWidget);
    guest.connect();
    await tester.pumpAndSettle();
    expect(find.byType(JoinRoomScreen), findsNothing);
    expect(find.text('You joined as a guest'), findsOneWidget);
    expect(find.text('Room ABC123'), findsOneWidget);
  });

  testWidgets('relay guests can retry and return to the existing party screen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final guest = await _open(tester, AppRoutes.watchParty);
    final original = tester.element(find.byType(WatchPartyScreen));
    await tester.tap(find.text('Join a room'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'https://relay.example.org/join?room=TestRoom12&token=example_guest_token',
    );
    for (var attempt = 0; attempt < 2; attempt++) {
      await tester.tap(find.text('Join'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Join').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Connecting…'), findsOneWidget);
      if (attempt == 0) {
        guest.fail();
        await tester.pumpAndSettle();
        expect(find.text('Room not found or expired.'), findsOneWidget);
      }
    }
    guest.connect();
    await tester.pumpAndSettle();
    expect(find.byType(JoinRoomScreen), findsNothing);
    expect(tester.element(find.byType(WatchPartyScreen)), same(original));
    expect(find.text('Room TestRoom12'), findsOneWidget);
  });

  testWidgets('joining does not dismiss a player opened above the form', (
    tester,
  ) async {
    final guest = await _open(tester, AppRoutes.watchPartyJoin);
    await tester.enterText(find.byType(TextField), 'ABC123');
    await tester.tap(find.text('Join'));
    await tester.pump();
    final navigator = rootNavigatorKey.currentState!;
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const Text('Player')),
    );
    guest.connect();
    await tester.pumpAndSettle();
    expect(find.text('Player'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byType(JoinRoomScreen), findsNothing);
    expect(find.text('You joined as a guest'), findsOneWidget);
  });
}
