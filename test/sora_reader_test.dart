import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/addons/application/addon_capabilities.dart';
import 'package:mirushin/features/addons/application/legacy_addon_access.dart';
import 'package:mirushin/features/addons/application/sora_addons_provider.dart';
import 'package:mirushin/features/addons/data/sora_addon_store.dart';
import 'package:mirushin/features/addons/data/sora_js_runtime.dart';
import 'package:mirushin/features/addons/domain/sora_models.dart';
import 'package:mirushin/features/addons/domain/sora_reader.dart';
import 'package:mirushin/features/addons/presentation/addon_page_reader.dart';
import 'package:mirushin/features/addons/presentation/sora_reader_page.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/settings/application/mirushin_backup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Strings extends LocalizationsDelegate<AppLocalizations> {
  const _Strings();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<AppLocalizations> load(Locale locale) async =>
      AppLocalizations(locale, const {}, const {});
  @override
  bool shouldReload(_Strings old) => false;
}

class _Installed extends SoraAddonsController {
  _Installed(this.addon);
  final SoraInstalledAddon addon;
  @override
  SoraAddonsState build() =>
      SoraAddonsState(loading: false, installed: [addon]);
}

class _ReaderRuntime extends SoraJsRuntime {
  _ReaderRuntime() : super(store: SoraAddonStore());
  @override
  Future<List<SoraSearchResult>> searchResults({
    required SoraInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<SoraTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) async => [
    SoraSearchResult(
      addonId: addon.id,
      addonName: 'Demo',
      title: 'Found $keyword',
      image: '',
      href: 'demo',
      languageCode: languageCode,
      query: keyword,
      score: 1,
    ),
  ];

  @override
  Future<Object?> readResource(
    SoraInstalledAddon addon,
    String href, {
    required bool pages,
  }) async => pages
      ? {
          'paragraphs': ['Text $href'],
        }
      : [
          for (final i in ['one', 'two']) {'href': i, 'title': 'Chapter $i'},
        ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const policy = AddonContentPolicy.fromPolicy(
    ContentSafetyPolicy(distribution: DistributionProfile.desktop),
  );
  SoraAddonManifest manifest(String type) => SoraAddonManifest.fromJson({
    'sourceName': 'Demo',
    'type': type,
    'scriptUrl': 'demo.js',
    'baseUrl': 'https://library.example.org/',
    'pageHosts': ['img.example.org'],
  });
  test(
    'web migrates existing modules and can import, back up and restore readers',
    () async {
      const prefix = 'mirushin.web_file.mirushin_web/sora_addons/';
      const old = {
        'sourceName': 'Existing',
        'author': 'Example',
        'scriptUrl': 'existing.js',
        'type': 'anime',
      };
      SharedPreferences.setMockInitialValues({
        '${prefix}registry.json': jsonEncode({
          'addons': [
            {
              'id': 'existing-web',
              'manifest': old,
              'manifestUrl': 'mirushin-local-addon://clipboard/legacy',
              'enabled': false,
            },
          ],
        }),
        '${prefix}existing-web/manifest.json': jsonEncode(old),
        '${prefix}existing-web/module.js': '// existing',
      });
      final store = SoraAddonStore();
      final original = (await store.loadInstalled()).single;
      expect(await store.readScript(original), '// existing');
      Map<String, Object> entry(String name, String type) => {
        'manifestUrl': 'mirushin-local-addon://clipboard/old-$name',
        'localFiles': {
          'manifest': {
            'name': '$name.json',
            'content': jsonEncode({
              'sourceName': name,
              'author': 'Example',
              'scriptUrl': '$name.js',
              'type': type,
            }),
          },
          'script': {'name': '$name.js', 'content': '// $type'},
        },
      };
      final bundle = jsonEncode({
        'addons': [entry('Reader', 'manga'), entry('Text', 'novel')],
      });
      for (var i = 0; i < 2; i++) {
        final result = await store.importInstalledJson(bundle);
        expect(result.failures, isEmpty);
        expect(result.installed, 2);
        expect(result.addonIds.first, 'reader-1e809830');
      }
      final installed = await store.loadInstalled();
      expect(installed.map((a) => a.manifest.sourceName), [
        'Reader',
        'Text',
        'Existing',
      ]);
      expect(installed.last.enabled, isFalse);
      final backup = await MiruShinBackupService.create();
      final exported = await backup.createBackupJson();
      await store.remove(installed.first.id);
      await expectLater(
        store.readScript(installed.first),
        throwsA(isA<SoraAddonException>()),
      );
      await backup.importBackupJson(exported);
      expect((await store.loadInstalled()).length, 3);
      expect(await store.readScript(installed.first), '// manga');
      expect(await store.readScript(original), '// existing');
      final sync = await store.reconcileInstalledJson(bundle);
      expect(sync.failures, isEmpty);
      expect((await store.loadInstalled()).length, 2);
      expect(
        (jsonDecode(await store.exportInstalledJson())['addons'] as List),
        hasLength(2),
      );
    },
    skip: !kIsWeb,
  );

  test('reader manifests are explicit, separate from generic video', () {
    for (final t in ['video', 'all', 'anime', 'multi', '']) {
      expect(legacyReadingTypes(manifest(t)), isEmpty);
    }
    final manga = manifest('manga/manhwa/manhua');
    expect(legacyReadingTypes(manga), addonComicTypes);
    expect(legacyVideoTypes(manga), isEmpty);
    expect(legacyReadingTypes(manifest('novel')), {'novel'});
    final addon = SoraInstalledAddon.fromJson({
      'id': 'reader',
      'enabled': true,
      'manifest': {...manga.toJson(), 'classification': 'adult'},
    });
    const adult = ContentSafetyPolicy(
      distribution: DistributionProfile.desktop,
      deviceAdultConfirmed: true,
      deviceAdultOptIn: true,
    );
    expect(canBrowseSoraReader(addon, const ContentSafetyPolicy()), isFalse);
    expect(canBrowseSoraReader(addon, adult), isTrue);
    expect(
      canBrowseSoraReader(
        addon,
        const ContentSafetyPolicy(
          distribution: DistributionProfile.officialWeb,
          deviceAdultConfirmed: true,
          deviceAdultOptIn: true,
        ),
      ),
      isFalse,
    );
    expect(canBrowseSoraReader(addon.copyWith(enabled: false), adult), isFalse);
  });
  test(
    'chapters preserve order, zero, fractional and distinct translation IDs',
    () {
      final chapters = soraChapters(
        jsonEncode({
          'chapters': [
            {'number': 0, 'href': 'a'},
            {'number': 0.5, 'href': 'b'},
            {'number': 0.5, 'href': 'c'},
            {'number': 1, 'href': 'b'},
            {'number': 2, 'href': 'x', 'classification': 'adult'},
          ],
        }),
        policy,
      );
      expect(chapters.map((e) => e.href), ['a', 'b', 'c']);
      expect(chapters.first.label, '0');
      expect(chapters.last.label, '0.5');
      expect(soraChapters([], policy), isEmpty);
    },
  );
  test(
    'reader pages fail closed on bad schemes, hosts, sizes and classifications',
    () {
      final m = manifest('manga');
      const page = 'https://img.example.org/p.jpg';
      expect(
        soraReading(
          {
            'pages': [
              page,
              {'url': page},
            ],
          },
          m,
          policy,
        ).images.length,
        2,
      );
      for (final bad in [
        [],
        ['http://img.example.org/0'],
        ['https://public.example.net/a'],
        ['https://user:pass@img.example.org/'],
        ['https://img.example.org:9443/'],
        [
          {'url': page, 'artworkClassification': 'adult'},
        ],
        List.filled(501, page),
        {
          'paragraphs': ['A'],
          'classification': 'adult',
        },
        {
          'pages': [page],
          'classification': 'unknown',
        },
        {
          'paragraphs': [''],
        },
      ]) {
        expect(() => soraReading(bad, m, policy), throwsA(anything));
      }
      expect(
        soraReading(
          {
            'paragraphs': ['Text'],
          },
          m,
          policy,
        ).paragraphs,
        ['Text'],
      );
    },
  );
  testWidgets('browse, move between chapters, resume and revoke access', (
    tester,
  ) async {
    final addon = SoraInstalledAddon.fromJson({
      'id': 'book',
      'enabled': true,
      'manifest': manifest('novel').toJson(),
    });
    SharedPreferences.setMockInitialValues({
      'legacyAddons.enabled.v1': true,
      'legacyAddons.acknowledgedIds.v1': <String>['book'],
    });
    final container = ProviderContainer(
      overrides: [
        soraAddonsProvider.overrideWith(() => _Installed(addon)),
        soraJsRuntimeProvider.overrideWith((_) => _ReaderRuntime()),
        metadataContentPolicyProvider.overrideWithValue(
          const ContentSafetyPolicy(distribution: DistributionProfile.desktop),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(legacyAddonAccessProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openSoraReader(context, addon),
                child: const Text('Browse'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tester.pumpAndSettle();
    await tap('Browse');
    await tester.enterText(find.byType(TextField), 'Book');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tap('Found Book');
    await tap('Chapter one');
    expect(find.text('Text one'), findsOneWidget);
    await tap('Next chapter');
    expect(find.text('Text two'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap('Continue reading');
    expect(find.text('Text two'), findsOneWidget);
    await container.read(legacyAddonAccessProvider.notifier).setEnabled(false);
    await tester.pumpAndSettle();
    expect(find.text('Text two'), findsNothing);
    expect(
      find.text('Reading stopped due to content settings.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'text sections render as inert text and save the current section',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final seen = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: AddonPageReader(
            title: 'Reader',
            count: 2,
            asText: true,
            rtl: false,
            initialPage: 0,
            read: (i) async => Uint8List.fromList(utf8.encode('Section $i')),
            onPage: (i) async {
              seen.add(i);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Section 0',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Section 1',
        ),
        findsOneWidget,
      );
      expect(seen, [0, 1]);
    },
  );
}
