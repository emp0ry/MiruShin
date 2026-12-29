import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/mirushin_id/application/automatic_connections.dart';
import 'package:mirushin/features/mirushin_id/application/connection_transfer.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/mirushin_id/presentation/mirushin_id_section.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/reader/reader_sync_setting.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

const _title = 'r.mal.anime.42';
const _other = 'r.mal.anime.66';

class _Transfer extends Fake implements ConnectionTransfer {}

class _Database extends Fake implements CanonicalLibraryDatabase {}

// Exercise the repository's real consent stream with a controllable local row.
class _ReaderStore extends ReaderRepository {
  _ReaderStore(String owner, MirushinIdController identity)
    : super(_Database(), owner, identity: identity);

  Future<ReaderMap?> row = Future.value();

  @override
  Future<ReaderMap?> read(String book, String kind, [String? slot]) => row;

  @override
  Future<void> put(String book, String kind, String slot, Map data) async {
    row = Future.value(ReaderMap.from(data));
  }

  @override
  Future<void> prepare(String book) async {}
}

class _Settings extends SettingsController {
  @override
  Future<void> get ready => Future.value();
}

class _Auth extends Fake implements GoTrueClient {
  @override
  Stream<AuthState> get onAuthStateChange => const Stream.empty();
  @override
  Session? get currentSession => null;
  @override
  void startAutoRefresh() {}
  @override
  void stopAutoRefresh() {}
}

class _Server extends Fake implements MirushinIdClient {
  @override
  final auth = _Auth();
  @override
  String? get connectionBinding => null;
  @override
  final config = const MirushinIdConfig(url: '', publishableKey: '');
  @override
  final user = const User(
    id: 'fixture',
    appMetadata: {},
    userMetadata: {},
    aud: 'authenticated',
    createdAt: '',
  );
  @override
  Future<void> restore() async {}
  @override
  Future<void> dispose() async {}

  final doc = <String, Object?>{};
  final settings = portableSettings(const SettingsState());
  int revision = 0;
  int settingsRevision = 1;
  int attempts = 0;
  bool quotaReached = false;
  final writes = <DateTime>[];
  Completer<void>? holdWrite;

  Future<void> _write() async {
    attempts++;
    await holdWrite?.future;
    if (quotaReached) {
      throw const PostgrestException(
        message: 'Write quota reached',
        code: 'PT429',
      );
    }
    writes.add(clock.now());
  }

  @override
  Future<Map<String, dynamic>> account() async => {
    'settings_enabled': true,
    'settings': Map.of(settings),
    'revision': settingsRevision,
    'portable_enabled': true,
    'portable_version': 2,
    'portable_choices': 1,
    'portable_extensions': 1,
    'portable_revision': revision,
  };

  @override
  Future<Map<String, dynamic>> updateSettings(
    String owner,
    int revision,
    Map<String, Object?> delta,
  ) async {
    await _write();
    settingsRevision++;
    settings.addAll(delta);
    settings.removeWhere((_, value) => value == null);
    return account();
  }

  @override
  Future<Map<String, dynamic>> portable(
    String owner, {
    int? expected,
    Map<String, Object?>? changes,
    List<String>? activity,
    bool extended = false,
    bool choices = false,
  }) async {
    if (changes != null) {
      await _write();
      doc.addAll(changes);
      doc.removeWhere((_, v) => v == null);
      revision++;
    }
    return {
      'revision': revision,
      'doc': Map.of(doc),
      'recent': doc.keys.where((k) => k.startsWith('r.')).toList(),
    };
  }
}

class _Device {
  final server = _Server();
  SettingsState settings = const SettingsState();
  late MirushinIdController account;

  Future<void> start() async {
    account = MirushinIdController(
      server,
      _Settings(),
      () => settings,
      readAddonRegistry: () async => null,
    );
    await account.initialize();
    await account.refresh();
    if (!account.syncEnabled) await account.setSyncEnabled(true);
    if (!account.portableEnabled) await account.setPortable(true);
    expect(account.syncError, isFalse);
  }

  Future<void> move(int offset) =>
      account.recordPoint(_title, (season: 1, part: 1, offset: offset));
}

void _scenario(String name, Future<void> Function(WidgetTester, _Device) body) {
  testWidgets(name, (tester) async {
    SharedPreferences.setMockInitialValues({});
    final start = tester.binding.clock.now();
    final initial = DateTime.utc(2026);
    final device = _Device();
    await withClock(
      Clock(() => initial.add(tester.binding.clock.now().difference(start))),
      () async {
        await device.start();
        try {
          expect(device.server.writes, hasLength(1));
          await body(tester, device);
        } finally {
          device.account.dispose();
        }
      },
    );
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const locale = Locale('ru');
  late AppLocalizations strings;
  setUpAll(() async {
    strings = await AppLocalizations.load(locale);
  });

  _scenario('combined reader and player pull keeps local device options', (
    tester,
    d,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      portablePlayerKey,
      '{"volume":0.4,"playerBackend":"fvp"}',
    );
    d.server.doc.addAll({
      'reader': 'rightToLeft',
      'playbackSpeed': 1.5,
      'playerBackend': 'mpv',
    });
    d.server.revision++;
    await d.account.refresh();
    expect(d.account.syncError, isFalse);
    expect(prefs.getString(readerDirectionKey), 'rightToLeft');
    expect(jsonDecode(prefs.getString(portablePlayerKey)!), {
      'volume': .4,
      'playerBackend': 'fvp',
      'playbackSpeed': 1.5,
    });
    expect(d.account.hasPending, isFalse);
    expect(d.server.attempts, 1);
  });

  _scenario(
    'an eligible exit flush is bounded and does not duplicate slow writes',
    (tester, d) async {
      await tester.pump(const Duration(minutes: 3));
      final hold = d.server.holdWrite = Completer<void>();
      await d.move(100);
      final exit = d.account.flushPending();
      await tester.pump(const Duration(milliseconds: 1200));
      await exit;
      expect(d.server.attempts, 2);
      expect(d.account.hasPending, isTrue);
      expect(d.account.syncing, isTrue);
      hold.complete();
      await tester.pump();
      expect(d.account.syncing, isFalse);
      expect(d.account.hasPending, isFalse);
      expect(parseResume(d.server.doc[_title])?.offset, 100);
      expect(d.server.attempts, 2);
    },
  );

  _scenario('a full hour of app switches stays within the write budget', (
    tester,
    d,
  ) async {
    for (var i = 1; i < 120; i++) {
      await tester.pump(const Duration(seconds: 30));
      await d.move(i * 30);
      d.account.pause();
      await tester.pump();
      d.account.resume();
      await d.account.refreshForResume();
    }
    expect(d.server.attempts, 20);
    for (var i = 1; i < d.server.writes.length; i++) {
      final interval = d.server.writes[i].difference(d.server.writes[i - 1]);
      expect(interval.inSeconds, greaterThanOrEqualTo(180));
    }
    expect(d.account.hasPending, isTrue);
    await tester.pump(const Duration(seconds: 30));
    expect(parseResume(d.server.doc[_title])?.offset, 3570);
    expect(d.account.hasPending, isFalse);
  });

  Future<void> openAccount(
    WidgetTester tester,
    _Device d, {
    ReaderRepository Function()? reader,
  }) async {
    d.account.automatic = AutomaticConnections(d.server, _Transfer());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mirushinIdProvider.overrideWithValue(d.account),
          if (reader != null)
            readerRepositoryProvider.overrideWith((_) => reader()),
        ],
        child: const MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: SingleChildScrollView(child: MirushinIdSection()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(strings.t('Manage account')));
    await tester.pumpAndSettle();
  }

  _scenario(
    'closing a profile during a reader consent read drops late results',
    (tester, d) async {
      for (final fail in [false, true]) {
        final store = _ReaderStore('closing', d.account);
        final loading = Completer<ReaderMap?>();
        store.row = loading.future;
        final values = store.consentChanges.toList();
        await tester.pump();
        store.dispose();
        await tester.pump();
        if (fail) {
          loading.completeError(StateError('closed'));
        } else {
          loading.complete({'enabled': true});
        }
        await tester.pump();
        expect(await values, isEmpty);
      }
    },
  );

  _scenario('reader sync shows the saved choice for the current profile', (
    tester,
    d,
  ) async {
    d.account.account!['reader_sync_version'] = 1;
    final first = _ReaderStore('first', d.account);
    final second = _ReaderStore('second', d.account);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await first.setConsent(true);
    var current = first;
    await openAccount(tester, d, reader: () => current);
    final setting = find.byType(ReaderSyncSetting);
    final toggle = find.descendant(
      of: setting,
      matching: find.byType(CompactSwitch),
    );
    bool enabled() => tester.widget<CompactSwitch>(toggle).value;
    expect(enabled(), isTrue);

    // The reader itself can also change the same setting.
    await first.setConsent(false);
    await tester.pumpAndSettle();
    expect(enabled(), isFalse);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(await first.consent, isTrue);
    expect(enabled(), isTrue);

    final scope = ProviderScope.containerOf(
      tester.element(setting),
      listen: false,
    );
    final loading = Completer<ReaderMap?>();
    second.row = loading.future;
    current = second;
    expect(scope.refresh(readerRepositoryProvider), same(second));
    await tester.pump();
    expect(tester.widget<ReaderSyncSetting>(setting).store, same(second));
    expect(
      find.text(strings.t('Sync reading position and settings')),
      findsOneWidget,
    );
    expect(toggle, findsNothing);
    expect(
      find.descendant(
        of: setting,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    loading.complete(null);
    await tester.pumpAndSettle();
    expect(enabled(), isFalse);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    current = first;
    scope.invalidate(readerRepositoryProvider);
    await tester.tap(find.text(strings.t('Manage account')));
    await tester.pumpAndSettle();
    expect(enabled(), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _scenario(
    'account screen separates last successful sync from a waiting edit',
    (tester, d) async {
      await openAccount(tester, d);
      final time = find.textContaining(strings.t('Last sync time'));
      final pending = find.text(strings.t('Waiting to sync'));
      expect(time, findsOneWidget);
      final label = tester.widget<Text>(time).data;
      expect(pending, findsNothing);
      await d.move(60);
      await tester.pump();
      expect(pending, findsOneWidget);
      expect(tester.widget<Text>(time).data, label);
      await tester.pump(const Duration(minutes: 3));
      await tester.pumpAndSettle();
      expect(pending, findsNothing);
      expect(tester.widget<Text>(time).data, isNot(label));
      await d.account.setSyncEnabled(false);
      await tester.pumpAndSettle();
      expect(time, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  _scenario('pause, resume and shutdown coalesce the latest durable position', (
    tester,
    d,
  ) async {
    for (var i = 1; i <= 25; i++) {
      await d.move(i * 10);
      d.account.pause();
      d.account.pause();
      await tester.pump(const Duration(seconds: 1));
      d.account.resume();
      await d.account.flushPending();
    }
    expect(d.server.attempts, 1);
    expect(d.account.hasPending, isTrue);
    expect(d.account.syncError, isFalse);
    d.account.dispose();
    await d.start();
    expect(d.account.resumePoint(_title)?.offset, 250);
    expect(d.server.attempts, 1);
    await tester.pump(const Duration(seconds: 154));
    expect(d.server.attempts, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(d.server.attempts, 2);
    expect(parseResume(d.server.doc[_title])?.offset, 250);
    expect(d.account.hasPending, isFalse);
  });

  _scenario(
    'a resume pull sees other titles without acknowledging unsent edits',
    (tester, d) async {
      final previousSync = d.account.lastSyncTime;
      await tester.pump(const Duration(seconds: 10));
      await d.move(230);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(portablePlayerKey, '{"playbackSpeed":1.75}');
      d.server.doc[_other] = '1/3/80';
      d.server.revision++;
      await d.account.refreshForResume();
      expect(d.account.resumePoint(_other)?.offset, 80);
      expect(d.account.resumePoint(_title)?.offset, 230);
      expect(d.server.attempts, 1);
      expect(d.account.lastSyncTime, previousSync);
      expect(readPortableMedia(prefs, null)['playbackSpeed'], 1.75);
      await tester.pump(const Duration(seconds: 170));
      expect(d.server.doc['playbackSpeed'], 1.75);
      expect(parseResume(d.server.doc[_title])?.offset, 230);
      expect(d.account.lastSyncTime, isNot(previousSync));
      expect(d.account.hasPending, isFalse);
    },
  );

  _scenario(
    'settings and playback share a write interval and both make progress',
    (tester, d) async {
      d.settings = const SettingsState(compactMode: true);
      d.account.localSettingsChanged();
      await d.move(25);
      await d.account.refresh();
      expect(d.server.attempts, 1);
      await tester.pump(const Duration(minutes: 3));
      expect(d.server.attempts, 2);
      await d.move(90);
      await tester.pump(const Duration(minutes: 3));
      expect(d.server.settings['compact'], isTrue);
      expect(parseResume(d.server.doc[_title])?.offset, 90);
      expect(d.server.attempts, 3);
      expect(d.account.hasPending, isFalse);
    },
  );

  _scenario('an interrupted first settings upload preserves a newer edit', (
    tester,
    d,
  ) async {
    await d.account.setSyncEnabled(false);
    await tester.pump(const Duration(minutes: 3));
    d.server.settings.clear();
    d.server.settingsRevision = 0;
    final hold = d.server.holdWrite = Completer<void>();
    final enable = d.account.setSyncEnabled(true);
    await tester.pump();
    expect(d.server.attempts, 2);
    d.settings = const SettingsState(compactCards: false);
    d.account.localSettingsChanged();
    await d.account.setViewSync(false);
    hold.complete();
    await enable;
    expect(d.server.settings['cards'], isTrue);
    expect(d.account.viewsEnabled, isFalse);
    await tester.pump(const Duration(minutes: 3));
    expect(d.server.settings.containsKey('cards'), isFalse);
    expect(d.account.syncError, isFalse);
    expect(d.account.viewsEnabled, isFalse);
  });

  for (final portable in [true, false]) {
    _scenario(
      'a settings toggle during a successful write still consumes the slot (portable=$portable)',
      (tester, d) async {
        final hold = d.server.holdWrite = Completer<void>();
        if (portable) {
          await d.move(111);
        } else {
          d.settings = const SettingsState(compactMode: true);
          d.account.localSettingsChanged();
        }
        await tester.pump(const Duration(minutes: 3));
        expect(d.server.attempts, 2);
        final toggle = d.account.setViewSync(true);
        await tester.pump();
        if (!portable) {
          d.settings = const SettingsState();
          d.account.localSettingsChanged();
        }
        await d.move(222);
        hold.complete();
        await toggle;
        expect(d.server.attempts, 2);
        expect(d.account.hasPending, isTrue);
        await tester.pump(const Duration(minutes: 3));
        expect(d.server.attempts, 3);
        expect(parseResume(d.server.doc[_title])?.offset, 222);
        if (!portable) {
          await tester.pump(const Duration(minutes: 3));
          expect(d.server.attempts, 4);
          expect(d.server.settings.containsKey('compact'), isFalse);
        }
      },
    );
  }

  _scenario('another device can exhaust the quota, retry only next hour', (
    tester,
    d,
  ) async {
    d.server.quotaReached = true;
    await d.move(123);
    await tester.pump(const Duration(minutes: 3));
    expect(d.server.attempts, 2);
    expect(d.account.hasPending, isTrue);
    await d.move(201);
    await d.account.flushPending();
    await d.account.refresh();
    await tester.pump(const Duration(minutes: 56));
    expect(d.server.attempts, 2);
    d.server.quotaReached = false;
    await tester.pump(const Duration(minutes: 1, seconds: 10));
    expect(d.server.attempts, 3);
    expect(parseResume(d.server.doc[_title])?.offset, 201);
    expect(d.account.hasPending, isFalse);
    expect(d.account.syncError, isFalse);
  });

  _scenario(
    'a pause during a write retains the newer seek until the next slot',
    (tester, d) async {
      final hold = d.server.holdWrite = Completer<void>();
      await d.move(200);
      await tester.pump(const Duration(minutes: 3));
      expect(d.server.attempts, 2);
      await d.move(65);
      d.account.pause();
      hold.complete();
      await tester.pump();
      d.account.resume();
      expect(d.server.attempts, 2);
      expect(d.account.resumePoint(_title)?.offset, 65);
      expect(d.account.hasPending, isTrue);
      await tester.pump(const Duration(minutes: 3));
      expect(parseResume(d.server.doc[_title])?.offset, 65);
      expect(d.server.attempts, 3);
    },
  );
}
