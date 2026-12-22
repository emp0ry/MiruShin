import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/features/addons/application/legacy_addon_access.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';
import 'package:mirushin/features/watch_party/presentation/watch_party_permission_controls.dart';
import 'package:mirushin/features/watch_party/presentation/watch_party_screen.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'guest sees the direct playback prompt once and can reopen after cancel',
    (tester) async {
      final controller = _GuestController();
      final addon = LegacyJsInstalledAddon.fromJson({
        'id': 'guest',
        'manifest': {'sourceName': 'Demo'},
      });
      final offer = WatchPartyDirectPlaybackOffer(
        addon,
        MediaItem.fromJson({
          'id': 'anilist:1',
          'externalIds': {'anilist_is_adult': 'false'},
        }),
        'video.example.org',
      );
      tester.view.physicalSize = const Size(375, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            watchPartyProvider.overrideWith(() => controller),
            legacyJsAddonsProvider.overrideWithBuild(
              (ref, _) =>
                  LegacyJsAddonsState(installed: [addon], loading: false),
            ),
            legacyAddonAccessProvider.overrideWithBuild(
              (ref, _) async =>
                  const LegacyAddonConsent(enabled: true, addonIds: {'guest'}),
            ),
            metadataContentPolicyProvider.overrideWithValue(
              ContentSafetyPolicy.current,
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: [_TestLocalizationsDelegate()],
            home: WatchPartyScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      controller.denied(null);
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      controller.denied(offer);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('video.example.org'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('Connect directly?'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      controller.denied(null);
      await tester.pump();
      await tester.tap(find.text('Allow in this tab'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Connect directly?'), findsNothing);
      expect(controller.retries, 0);
      await tester.tap(find.text('Retry'));
      expect(controller.retries, 1);
    },
  );

  testWidgets('host can grant the change stream permission', (
    WidgetTester tester,
  ) async {
    _HostWatchPartyController.lastStreamPermission = null;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          watchPartyProvider.overrideWith(_HostWatchPartyController.new),
        ],
        child: const _PermissionTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Change stream'), findsOneWidget);
    await tester.tap(find.widgetWithText(CompactSwitchTile, 'Change stream'));

    expect(_HostWatchPartyController.lastStreamPermission, isTrue);
  });

  testWidgets('host can copy the complete invite link again', (
    WidgetTester tester,
  ) async {
    MethodCall? clipboardCall;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') clipboardCall = call;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          watchPartyProvider.overrideWith(_HostWatchPartyController.new),
        ],
        child: const _PermissionTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('copy-watch-party-invite')));
    await tester.pump();

    expect(clipboardCall?.method, 'Clipboard.setData');
    expect(
      (clipboardCall?.arguments as Map<Object?, Object?>?)?['text'],
      _HostWatchPartyController.inviteUrl,
    );
    expect(find.text('Invite link copied'), findsOneWidget);
  });

  testWidgets('guest sees change stream in the granted controls', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: _PermissionTestApp(
          party: WatchPartyRoomState(
            role: WatchPartyRole.guest,
            status: WatchPartyConnectionStatus.connected,
            peerConnected: true,
            permissions: WatchPartyPermissions(canChangeStream: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Your controls'), findsOneWidget);
    expect(find.text('Change stream'), findsOneWidget);
    expect(find.byIcon(Icons.dns_rounded), findsOneWidget);
  });
}

class _GuestController extends WatchPartyController {
  int retries = 0;
  @override
  WatchPartyRoomState build() => const WatchPartyRoomState(
    role: WatchPartyRole.guest,
    status: WatchPartyConnectionStatus.connected,
    peerConnected: true,
  );
  void denied(WatchPartyDirectPlaybackOffer? offer) {
    state = state.copyWith(
      lastError: 'Denied (HTTP 403).',
      directPlayback: offer,
    );
  }

  @override
  void retryHostSource() => retries++;
}

class _PermissionTestApp extends ConsumerWidget {
  const _PermissionTestApp({this.party});

  final WatchPartyRoomState? party;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final WatchPartyRoomState current = party ?? ref.watch(watchPartyProvider);
    return MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        _TestLocalizationsDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: WatchPartyPermissionControls(party: current)),
    );
  }
}

class _TestLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _TestLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(
      AppLocalizations(
        locale,
        const <String, String>{},
        const <String, String>{},
      ),
    );
  }

  @override
  bool shouldReload(_TestLocalizationsDelegate old) => false;
}

class _HostWatchPartyController extends WatchPartyController {
  static const String inviteUrl =
      'https://relay.example.com/join?room=RelayRoom123456'
      '&token=guest_join_token_1234567890';
  static bool? lastStreamPermission;

  @override
  WatchPartyRoomState build() {
    return const WatchPartyRoomState(
      role: WatchPartyRole.host,
      status: WatchPartyConnectionStatus.connected,
      peerConnected: true,
      roomCode: 'RelayRoom123456',
      inviteUrl: inviteUrl,
    );
  }

  @override
  void setGuestStreamChangeAllowed(bool allowed) {
    lastStreamPermission = allowed;
  }
}
