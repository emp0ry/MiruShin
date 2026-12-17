import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/content/age_assurance.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/core/content/platform_age_provider.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/core/widgets/media_poster_card.dart';
import 'package:mirushin/core/widgets/poster_image.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/profile/application/anilist_user_settings_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/settings/presentation/content_safety_section.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppLocalizations.load(const Locale('en'));
    const directory = String.fromEnvironment('MIRUSHIN_TEST_SCREENSHOTS');
    if (directory.isNotEmpty) {
      final font = FontLoader('M PLUS Rounded 1c')
        ..addFont(rootBundle.load('assets/fonts/RoundedRegular.ttf'));
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await Future.wait([font.load(), icons.load()]);
    }
  });

  test(
    'saved adult opt-in needs a live age record for the same account',
    () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer(
        overrides: [settingsProvider.overrideWith(_TrackerSettings.new)],
      );
      addTearDown(container.dispose);
      final settings = container.read(settingsProvider.notifier);
      final first = _AgeAccountClient();
      final controller = MirushinIdController(
        first,
        settings,
        SettingsState.new,
      );
      await controller.initialize();
      expect(controller.adultEligible, isFalse);
      first.ageRecord.complete({'age': 'adult_self_attested'});
      await Future<void>.delayed(Duration.zero);
      expect(controller.adultEligible, isTrue);
      controller.setTmdbAdultOptIn(true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.tmdbAdultOptIn, isTrue);
      controller.dispose();

      final restored = _AgeAccountClient();
      final restarted = MirushinIdController(
        restored,
        settings,
        SettingsState.new,
      );
      addTearDown(restarted.dispose);
      await restarted.initialize();
      expect(restarted.tmdbAdultOptIn, isFalse);
      restored.ageRecord.complete({'age': 'adult_self_attested'});
      await Future<void>.delayed(Duration.zero);
      expect(
        restarted.tmdbAdultOptIn,
        DistributionProfile.current.remembersAdultOptIn,
      );
      restored.ageRecord = Completer()..complete({'age': 'underage'});
      await restarted.refresh();
      expect(restarted.knownMinor, isTrue);
      expect(restarted.tmdbAdultOptIn, isFalse);
      restored.ageRecord = Completer()
        ..complete({'age': 'adult_self_attested'});
      await restarted.refresh();
      expect(restarted.tmdbAdultOptIn, isFalse);
    },
  );

  testWidgets(
    'guest content switch applies to the display and survives restart',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(800, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final screen = GlobalKey();
      Widget page() => ProviderScope(
        overrides: [platformAgeProvider.overrideWith(_UnknownDeviceAge.new)],
        child: MaterialApp(
          title: 'MiruShin',
          theme: AppTheme.dark(),
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: RepaintBoundary(
            key: screen,
            child: const Scaffold(body: _SampleCatalog()),
          ),
        ),
      );

      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      Finder card(String title) => find.byWidgetPredicate(
        (widget) => widget is MediaPosterCard && widget.item.title == title,
      );
      expect(card('General Test Pattern'), findsOneWidget);
      if (!DistributionProfile.current.allowsOrdinaryMature) {
        expect(card('Mature Test Pattern'), findsNothing);
        expect(
          find.byKey(const ValueKey('mirushin-id-tmdb-adult-opt-in')),
          findsNothing,
        );
        return;
      }
      expect(card('Mature Test Pattern'), findsOneWidget);
      final tracks = find.descendant(
        of: find.byType(ContentSafetySection),
        matching: find.byKey(CompactSwitch.trackKey),
      );
      expect(tracks, findsNWidgets(3));
      for (var i = 0; i < 3; i++) {
        expect(tester.getSize(tracks.at(i)), const Size(38, 22));
      }
      final adult = tester.widget<CompactSwitchTile>(
        find.byKey(const ValueKey('mirushin-id-tmdb-adult-opt-in')),
      );
      expect(adult.value, isFalse);
      expect(adult.onChanged, isNull);
      await _capture(tester, screen, 'before');

      await tester.tap(find.byKey(const ValueKey('content-safety-mature')));
      await tester.pumpAndSettle();
      expect(card('General Test Pattern'), findsOneWidget);
      expect(card('Mature Test Pattern'), findsNothing);
      await _capture(tester, screen, 'after');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(card('General Test Pattern'), findsOneWidget);
      expect(card('Mature Test Pattern'), findsNothing);
    },
  );

  testWidgets(
    'adult opt-in, viewer preference and blur update visible catalog cards',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final sample = [
        MediaItem.fromJson({
          'id': 'tmdb:movie:1',
          'title': 'The Archive',
          'type': 'movie',
          'posterUrl': 'https://fixture.test/archive.png',
          'externalIds': {
            'tmdb_adult': 'true',
            'poster_classification': 'sensitive',
            'poster_classified_url': 'https://fixture.test/archive.png',
          },
        }),
        MediaItem.fromJson({
          'id': 'anilist:2',
          'title': 'Village Stories',
          'type': 'anime',
          'posterUrl': 'https://fixture.test/prohibited.png',
          'externalIds': {
            'anilist_is_adult': 'true',
            'poster_classification': 'explicit',
            'poster_classified_url': 'https://fixture.test/prohibited.png',
          },
        }),
        MediaItem.fromJson({
          'id': 'mal:3',
          'title': 'Night Train',
          'type': 'anime',
          'externalIds': {'mal_nsfw': 'gray'},
        }),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(_TrackerSettings.new),
            platformAgeProvider.overrideWith(_UnknownDeviceAge.new),
            mirushinIdProvider.overrideWith((ref) {
              final account = _TestAccount(ref.read(settingsProvider.notifier));
              ref.onDispose(account.dispose);
              return account;
            }),
            aniListRemoteUserSettingsProvider.overrideWith(_ViewerSettings.new),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: Scaffold(
              body: SingleChildScrollView(child: _SampleCatalog(items: sample)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(_SampleCatalog)),
      );
      final account = container.read(mirushinIdProvider)! as _TestAccount;
      final optIn = find.byKey(const ValueKey('mirushin-id-tmdb-adult-opt-in'));
      final blur = find.byKey(const ValueKey('content-safety-artwork-blur'));
      if (!DistributionProfile.current.allowsNeutralAdultMetadata) {
        expect(optIn, findsNothing);
        expect(find.byType(MediaPosterCard), findsNothing);
        return;
      }
      expect(tester.widget<CompactSwitchTile>(optIn).onChanged, isNull);
      expect(find.byType(MediaPosterCard), findsNothing);
      account.setAgeConfirmed(true);
      await tester.pumpAndSettle();
      expect(find.byType(MediaPosterCard), findsNothing);
      await tester.tap(optIn);
      await tester.pumpAndSettle();
      expect(find.text('The Archive'), findsOneWidget);
      expect(find.text('Night Train'), findsOneWidget);
      expect(find.text('Village Stories'), findsNothing);
      expect(
        tester
            .widget<SensitiveArtworkBlur>(find.byType(SensitiveArtworkBlur))
            .enabled,
        isTrue,
      );
      await tester.tap(blur);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SensitiveArtworkBlur>(find.byType(SensitiveArtworkBlur))
            .enabled,
        isFalse,
      );
      container
          .read(aniListRemoteUserSettingsProvider.notifier)
          .accept(
            const AniListUserSettings(viewerId: 42, displayAdultContent: true),
          );
      await tester.pumpAndSettle();
      expect(find.text('Village Stories'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is PosterImage && widget.imageUrl.contains('prohibited'),
        ),
        findsNothing,
      );
      final viewer = container.read(aniListRemoteUserSettingsProvider.notifier);
      viewer.accept(const AniListUserSettings(viewerId: 42));
      await tester.pumpAndSettle();
      expect(find.text('Village Stories'), findsNothing);
      expect(find.text('The Archive'), findsOneWidget);
      await tester.tap(optIn);
      await tester.pumpAndSettle();
      expect(find.byType(MediaPosterCard), findsNothing);
      await tester.tap(optIn);
      await tester.pumpAndSettle();
      expect(find.text('The Archive'), findsOneWidget);
      account.setAgeConfirmed(false);
      await tester.pumpAndSettle();
      expect(find.byType(MediaPosterCard), findsNothing);
    },
  );
}

class _AgeAccountClient extends Fake implements MirushinIdClient {
  Completer<Map<String, dynamic>> ageRecord = Completer();
  @override
  final auth = _AgeAuth();
  @override
  final config = const MirushinIdConfig(url: '', publishableKey: '');
  @override
  User? get user => auth.currentSession?.user;
  @override
  Future<void> restore() async {}
  @override
  Future<Map<String, dynamic>> account() => ageRecord.future;
  @override
  Future<void> dispose() async {}
}

class _AgeAuth extends Fake implements GoTrueClient {
  @override
  Stream<AuthState> get onAuthStateChange => const Stream.empty();
  @override
  final currentSession = _AgeSession();
  @override
  void startAutoRefresh() {}
  @override
  void stopAutoRefresh() {}
}

class _AgeSession extends Fake implements Session {
  @override
  final user = const User(
    id: 'fixture-account',
    appMetadata: {},
    userMetadata: {},
    aud: 'authenticated',
    createdAt: '2020-01-01',
    emailConfirmedAt: '2020-01-01',
  );
  @override
  int get expiresAt => DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
}

class _TestAccount extends MirushinIdController {
  _TestAccount(SettingsController settings)
    : super(
        MirushinIdClient(
          const MirushinIdConfig(
            url: 'https://fixture.test',
            publishableKey: 'sb_publishable_fixture',
          ),
        ),
        settings,
        SettingsState.new,
      );

  bool _confirmed = false;
  @override
  bool get adultEligible => _confirmed;

  void setAgeConfirmed(bool value) {
    _confirmed = value;
    if (!value) setTmdbAdultOptIn(false);
    notifyListeners();
  }
}

class _TrackerSettings extends SettingsController {
  @override
  Future<void> get ready => Future.value();

  @override
  SettingsState build() => SettingsState(
    anilistViewerId: 42,
    anilistAccessToken: 'fixture-only',
    anilistExpiresAt: DateTime.now().add(const Duration(days: 1)),
  );
}

class _ViewerSettings extends AniListRemoteUserSettingsController {
  @override
  Future<AniListUserSettings> build() async =>
      const AniListUserSettings(viewerId: 42);
}

class _UnknownDeviceAge extends PlatformAge {
  @override
  Future<AgeAssurance> build() async => AgeAssurance.unknown;
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey screen,
  String state,
) async {
  const directory = String.fromEnvironment('MIRUSHIN_TEST_SCREENSHOTS');
  if (directory.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(
      '$directory/mirushin-content-safety-$state.png',
    ).writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

class _SampleCatalog extends ConsumerWidget {
  const _SampleCatalog({this.items});

  final List<MediaItem>? items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final general = MediaItem.fromJson({
      'id': 'tmdb:movie:1',
      'title': 'General Test Pattern',
      'type': 'movie',
      'externalIds': {'tmdb_adult': 'false'},
    });
    final mature = MediaItem.fromJson({
      'id': 'tmdb:movie:2',
      'title': 'Mature Test Pattern',
      'type': 'movie',
      'externalIds': {'tmdb_adult': 'false', 'tmdb_certification': 'TV-MA'},
    });
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ContentSafetySection(),
          const SizedBox(height: 22),
          const Text('Synthetic catalog'),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final item in (items ?? [general, mature]).where(
                policy.allowsMedia,
              ))
                SizedBox(
                  width: 162,
                  height: 252,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: MediaPosterCard(item: item),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
