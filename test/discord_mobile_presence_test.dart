import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/core/utils/settings_preferences.dart';
import 'package:mirushin/features/mirushin_id/application/automatic_connections.dart';
import 'package:mirushin/features/mirushin_id/application/connection_transfer.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/mirushin_id/data/sealed_connections.dart';
import 'package:mirushin/features/player/application/discord_connection.dart';
import 'package:mirushin/features/player/data/discord_activity.dart';
import 'package:mirushin/features/player/data/discord_mobile_presence.dart';
import 'package:mirushin/features/player/data/discord_rpc_service.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Client implements MirushinIdClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DiscordRpcPresence _presence({
  String title = 'Frieren',
  Duration position = const Duration(minutes: 5),
  bool isPlaying = true,
}) => DiscordRpcPresence(
  title: title,
  mediaType: MediaType.anime,
  position: position,
  duration: const Duration(minutes: 24),
  posterUrl: 'https://img.example/p.jpg',
  mediaUrl: 'https://anilist.co/anime/1',
  episodeNumber: 3,
  episodeCount: 28,
  isPlaying: isPlaying,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? Function(MethodCall call)? answer;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    calls.clear();
    answer = null;
    DiscordMobilePresence.reset();
    DiscordMobilePresence.debugSupported = true;
    messenger.setMockMethodCallHandler(DiscordMobilePresence.channel, (
      call,
    ) async {
      calls.add(call);
      return answer?.call(call);
    });
  });
  tearDown(() {
    DiscordMobilePresence.reset();
    debugDefaultTargetPlatformOverride = null;
  });

  test('the poster opens the title and the download button the website', () {
    Map<String, Object?> activity(String mediaUrl) => DiscordActivity.of(
      DiscordRpcPresence(
        title: 'Frieren',
        mediaType: MediaType.anime,
        position: Duration.zero,
        duration: const Duration(minutes: 24),
        mediaUrl: mediaUrl,
        isPlaying: true,
      ),
    ).toJson();
    Object? poster(Map<String, Object?> json) =>
        (json['assets']! as Map<String, Object?>)['large_url'];

    final linked = activity('https://mirushin.emp0ry.com/open/1');
    expect(poster(linked), 'https://mirushin.emp0ry.com/open/1');
    expect(linked['buttons'], [
      {
        'label': 'Open in MiruShin',
        'url': 'https://mirushin.emp0ry.com/open/1',
      },
      {
        'label': 'Download MiruShin',
        'url': 'https://mirushin.emp0ry.com/#downloads',
      },
    ]);
    expect(poster(activity('')), 'https://mirushin.emp0ry.com/');
  });

  Map<String, Object?> tokens(String suffix, {int expiresIn = 604800}) => {
    'access': 'access-$suffix',
    'refresh': 'refresh-$suffix',
    'expiresIn': expiresIn,
  };

  Future<ProviderContainer> container() async {
    final result = ProviderContainer();
    addTearDown(result.dispose);
    await result.read(settingsProvider.notifier).ready;
    await result.read(discordConnectionProvider.notifier).ready;
    return result;
  }

  test('the activity keeps the desktop fields', () {
    final json = DiscordActivity.of(_presence()).toJson();
    final times = json.remove('timestamps')! as Map;
    expect(json, {
      'name': 'MiruShin',
      'type': 3,
      'details': 'Frieren',
      'details_url': 'https://anilist.co/anime/1',
      'state': 'Episode 3 of 28',
      'state_url': 'https://anilist.co/anime/1',
      'assets': {
        'large_image': 'https://img.example/p.jpg',
        'large_text': 'Frieren',
        'large_url': isNotEmpty,
        'small_image': isNotEmpty,
        'small_text': 'MiruShin',
        'small_url': isNotEmpty,
      },
      'buttons': [
        {'label': 'Open in MiruShin', 'url': 'https://anilist.co/anime/1'},
        {'label': 'Download MiruShin', 'url': isNotEmpty},
      ],
    });
    expect(times['end'] - times['start'], 24 * 60);
    expect(
      DiscordActivity.of(_presence(isPlaying: false)).toJson(),
      isNot(contains('timestamps')),
    );
  });

  test(
    'sharing is opt-in across desktop and mobile, including startup',
    () async {
      expect(const SettingsState().discordRpcEnabled, isFalse);
      final preferences = await SharedPreferences.getInstance();
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          SettingsPreferences(preferences).readDiscordRpcEnabled(),
          isFalse,
          reason: '$platform',
        );
      }
    },
  );

  test(
    'a saved desktop choice survives startup and stays separate from mobile',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final prefs = SettingsPreferences(await SharedPreferences.getInstance());
      await prefs.saveDiscordRpcEnabled(true);
      final c = await container();
      expect(c.read(settingsProvider).discordRpcEnabled, isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(prefs.readDiscordRpcEnabled(), isFalse);
    },
  );

  test('Android uses the local Discord app, iOS waits for a sign-in', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await DiscordRpcService.configure(appEnabled: true, playerEnabled: true);
    await DiscordRpcService.updatePresence(_presence());
    expect(calls.single.method, 'show');
    expect(calls.single.arguments['token'], isNull);
    await DiscordRpcService.clearActivity();
    expect(calls.last.method, 'clear');

    DiscordMobilePresence.reset();
    DiscordMobilePresence.debugSupported = true;
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await DiscordRpcService.configure(appEnabled: true, playerEnabled: true);
    await DiscordRpcService.updatePresence(_presence());
    expect(calls, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  test('repeated updates are quiet and switching it off clears', () async {
    await DiscordRpcService.configure(appEnabled: true, playerEnabled: true);
    await DiscordRpcService.updatePresence(_presence());
    await DiscordRpcService.updatePresence(_presence());
    await DiscordRpcService.updatePresence(_presence(title: 'Other'));
    expect(calls, hasLength(1));
    await DiscordRpcService.configure(appEnabled: true, playerEnabled: false);
    expect(calls.map((c) => c.method), ['show', 'clear']);
    await DiscordRpcService.updatePresence(_presence());
    expect(calls, hasLength(2));
  });

  test('sign-in is stored, enables sharing and is used for updates', () async {
    final c = await container();
    answer = (call) => call.method == 'signIn' ? tokens('1') : null;
    expect(c.read(settingsProvider).discordRpcEnabled, isFalse);
    await c.read(discordConnectionProvider.notifier).signIn();
    expect(c.read(discordConnectionProvider).session!.access, 'access-1');
    expect(c.read(settingsProvider).discordRpcEnabled, isTrue);
    expect(await const AppSecureStorage().readDiscordSession(), isNotEmpty);
    expect(await const AppSecureStorage().exportBackupValues(), isEmpty);

    await DiscordRpcService.configure(appEnabled: true, playerEnabled: true);
    await DiscordRpcService.updatePresence(_presence());
    expect(calls.last.arguments['token'], 'access-1');

    await c.read(discordConnectionProvider.notifier).signOut();
    expect(calls.last.method, 'clear');
    expect(c.read(discordConnectionProvider).session, isNull);
    expect(await const AppSecureStorage().readDiscordSession(), isNull);
  });

  test('a cancelled sign-in is not an error', () async {
    final c = await container();
    answer = (_) => throw PlatformException(code: 'cancelled');
    await c.read(discordConnectionProvider.notifier).signIn();
    expect(c.read(discordConnectionProvider).failed, isFalse);
    expect(c.read(discordConnectionProvider).busy, isFalse);
    answer = (_) => throw PlatformException(code: 'unavailable');
    await c.read(discordConnectionProvider.notifier).signIn();
    expect(c.read(discordConnectionProvider).failed, isTrue);
  });

  test(
    'cancelling iOS sign-in leaves sharing off and permits a retry',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final c = await container();
      final controller = c.read(discordConnectionProvider.notifier);
      answer = (_) => throw PlatformException(code: 'cancelled');
      await controller.signIn();
      expect(c.read(settingsProvider).discordRpcEnabled, isFalse);
      expect(c.read(discordConnectionProvider).session, isNull);
      expect(await const AppSecureStorage().readDiscordSession(), isNull);

      answer = (call) => call.method == 'signIn' ? tokens('retry') : null;
      await controller.signIn();
      expect(c.read(discordConnectionProvider).session!.access, 'access-retry');
      expect(c.read(settingsProvider).discordRpcEnabled, isTrue);
    },
  );

  test('an old token is refreshed once and a refused one is kept', () async {
    final c = await container();
    final notifier = c.read(discordConnectionProvider.notifier);
    DiscordSession old(String refresh) => DiscordSession(
      access: 'old',
      refresh: refresh,
      expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
      name: 'Tester',
    );
    await notifier.restore(old('r1'));
    answer = (_) => tokens('2');
    expect(
      await Future.wait([notifier.accessToken(), notifier.accessToken()]),
      ['access-2', 'access-2'],
    );
    expect(calls.where((e) => e.method == 'refresh'), hasLength(1));
    expect(c.read(discordConnectionProvider).session!.name, 'Tester');

    await notifier.restore(old('r2'));
    answer = (_) => throw PlatformException(code: 'unavailable');
    expect(await notifier.accessToken(), 'old');
    answer = (_) => throw PlatformException(code: 'rejected');
    expect(await notifier.accessToken(), isNull);
    expect(c.read(discordConnectionProvider).rejected, isTrue);
    expect(c.read(discordConnectionProvider).session!.refresh, 'r2');
  });

  test('MiruShin ID moves the sign-in in its own encrypted copy', () async {
    final c = await container();
    final transfer = c.read(connectionTransferProvider);
    const group = ConnectionGroup.discord;
    expect(await transfer.capture(group), isNull);
    answer = (call) => call.method == 'signIn' ? tokens('1') : null;
    await c.read(discordConnectionProvider.notifier).signIn();
    final copy = (await transfer.capture(group))!;
    expect(copy['enabled'], isTrue);

    await c.read(discordConnectionProvider.notifier).signOut();
    c.read(settingsProvider.notifier).setDiscordRpcEnabled(false);
    await transfer.restore(group, copy, () => true);
    expect(await transfer.capture(group), copy);
    expect(c.read(settingsProvider).discordRpcEnabled, isTrue);

    final discord = AutomaticConnections(
      _Client(),
      transfer,
      kind: ConnectionScope.discord,
    );
    final main = AutomaticConnections(_Client(), transfer);
    addTearDown(discord.dispose);
    addTearDown(main.dispose);
    expect(ConnectionGroup.values.where(discord.accepts), [group]);
    expect(main.accepts(group), isFalse);
    expect(discord.scope('owner'), isNot(main.scope('owner')));
    // Builds without the SDK do not offer the group.
    DiscordMobilePresence.debugSupported = false;
    expect(discord.accepts(group), isFalse);
  });
}
