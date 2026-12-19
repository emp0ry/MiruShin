@TestOn('vm')
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/deep_links/mirushin_deep_link_service.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/watch_party/presentation/join_room_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

class _AccountClient extends MirushinIdClient {
  _AccountClient()
    : super(
        const MirushinIdConfig(
          url: 'https://fixture.example.test',
          publishableKey: 'sb_publishable_fixture',
          captchaPage: 'https://fixture.example.test/challenge',
        ),
      );

  final callbacks = <Uri>[];

  @override
  Future<void> restore() async {}

  @override
  Future<void> handleLink(Uri uri) async => callbacks.add(uri);
}

void main() {
  testWidgets(
    'native relay invites still reach the router after account startup',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const channel = MethodChannel('com.llfbandit.app_links/events');
      final messenger = tester.binding.defaultBinaryMessenger;
      var listens = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'listen') listens++;
        return null;
      });
      Future<void> deliver(String link) async {
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeSuccessEnvelope(link),
          (_) {},
        );
        await tester.pumpAndSettle();
      }

      final links = MiruShinDeepLinkService.instance..initialize();
      final client = _AccountClient();
      final account = MirushinIdController(
        client,
        SettingsController(),
        () => const SettingsState(),
      );
      addTearDown(account.dispose);
      await account.initialize();
      final router = buildAppRouter(AppRoutes.watchParty);
      addTearDown(router.dispose);
      links.attachRouter(router, setCatalogMode: (_) async {});
      addTearDown(() => links.detachRouter(router));
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: const [LibraryTestLabels()],
          ),
        ),
      );
      links.markNavigationReady(router);
      await tester.pumpAndSettle();

      await deliver(MirushinIdClient.callback.toString());
      expect(client.callbacks, contains(MirushinIdClient.callback));
      await deliver(
        'mirushin://watch-party/join?invite=https%3A%2F%2Frelay.example.org'
        '%2Fjoin%3Froom%3DTestRoom12%26token%3Dexample_guest_token',
      );
      expect(listens, 1);
      final screen = tester.widget<JoinRoomScreen>(find.byType(JoinRoomScreen));
      expect(screen.invite?.roomId, 'TestRoom12');
      expect(screen.invite?.joinToken, 'example_guest_token');
      expect(find.text('Custom relay'), findsOneWidget);
      expect(
        router.routeInformationProvider.value.uri.toString(),
        isNot(contains('example_guest_token')),
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
