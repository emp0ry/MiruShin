import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/features/mirushin_id/application/public_addon.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  PublicAddon? ref(String url, {bool configured = false}) =>
      PublicAddon.candidate(
        url: url,
        installationKey: 'a' * 64,
        extended: true,
        local: false,
        configurable: configured,
        rank: 7,
        enabled: false,
        paths: true,
      );
  test(
    'approved references preserve exact paths across two independent journals',
    () async {
      for (final url in [
        'https://example.com/manifest.json',
        'https://example.co.uk/manifest.json',
        'https://addon.example.com/manifest.json',
        'https://example.com/addon/manifest.json',
        'https://stremio.example.com/api/v2/manifest.json',
        'https://v3-cinemeta.strem.io/manifest.json',
      ]) {
        final a = ref(url)!;
        expect(PublicAddon.decode(a.key, a.value)?.url, url);
        expect(ref(url, configured: true), isNull);
        SharedPreferences.setMockInitialValues({});
        final first = PortableJournal(
          await SharedPreferences.getInstance(),
          'u',
        )..useServerVersion(2);
        await first.persist();
        await first.savePublicAddon(a, remove: false);
        const k = 'r.mal.manga.42';
        await first.checkpoint(k, (
          season: 0,
          part: 11.5,
          offset: 7,
        ), sourceHint: a.sourceHint);
        final doc = first.changes({}, 0);
        SharedPreferences.setMockInitialValues({});
        final second = PortableJournal(
          await SharedPreferences.getInstance(),
          'u',
        )..useServerVersion(2);
        await second.persist();
        await second.accept(doc, 1, {}, {}, recent: [k]);
        expect(second.resume(k), (season: 0, part: 11.5, offset: 7));
        expect(resumeSource(second.view[k]), a.sourceHint);
        expect(second.publicAddons.single.url, url);
        expect(second.publicAddons.single.rank, 7);
        expect(second.publicAddons.single.enabled, isFalse);
        await second.checkpoint(k, null);
        expect(resumeSource(second.view[k]), isNull);
      }
    },
  );
  test(
    'reject private, tenant, token, noncanonical and configured addresses at both ends',
    () {
      for (final s in [
        'user:pass@example.com',
        'alice.example.net',
        'example.com/%61ddon',
        'example.com/token',
        'example.com/aBc123',
        'example.com:443',
        '127.0.0.1',
        'example.com/..',
        'localhost',
        'internal.local',
        'api.sslip.io',
        'addon.example.org/user/8',
        'xn--foo.com',
        'example.com/addon?key=123',
        'example.com//addon',
        'example.com/secret',
        'example.com/config',
        '[::1]',
      ]) {
        final input = 'https://$s/manifest.json';
        expect(ref(input), isNull, reason: s);
        expect(PublicAddon.decode('p.x.${"a" * 32}', '$input/1'), isNull);
      }
      expect(parseResume('0/12/33@https://example.com'), isNull);
      expect(
        ref('https://example.org/manifest.json')!.sourceHint,
        isNot(ref('https://example.org/addon/manifest.json')!.sourceHint),
      );
    },
  );
  test('source hints never enable an addon and never hide fallbacks', () {
    NetworkAddon addon(String key) => NetworkAddon(
      key: key * 64,
      url: Uri.parse('https://example.org/manifest.json'),
      rawManifest: {
        'id': key,
        'name': 'Test',
        'version': '1.0.0',
        'types': ['movie'],
        'resources': ['stream'],
        'catalogs': [],
      },
      rawCapabilities: null,
      allowLocal: false,
    );
    final one = addon('a'), two = addon('b');
    expect(preferInstalledSource([one, two], two.sourceHint), [two, one]);
    expect(
      preferInstalledSource([
        one,
        two.withEnabled(false),
      ], two.sourceHint).first,
      one,
    );
    expect(preferInstalledSource([one], two.sourceHint), [one]);
    expect(two.copyAccess(allowLocal: true).sourceHint, isNull);
  });
  test('device-only changes keep the same player projection', () {
    const settings = PlayerSettings();
    final local = settings.copyWith(
      volume: .4,
      lastAudibleVolume: .4,
      playerBackend: PlayerBackend.fvp,
      windowWidth: 400,
      subtitleDelay: const Duration(seconds: 1),
    );
    final original = portablePlayerSettings(settings, extended: true);
    expect(portablePlayerSettings(local, extended: true), original);
    expect(
      portablePlayerSettings(
        local.copyWith(playbackSpeed: 1.75),
        extended: true,
      ),
      {...original, 'playbackSpeed': 1.75},
    );
  });

  test('old TV opacity values fit the portable numeric limit', () async {
    SharedPreferences.setMockInitialValues({
      portablePlayerKey: '{"subtitleBackgroundOpacity":0.5800000000000001}',
    });
    final data = readPortableMedia(await SharedPreferences.getInstance(), null);
    expect(data['subtitleBackgroundOpacity'], .58);
  });

  test(
    'portable player settings preserve intent but never carry device state',
    () async {
      SharedPreferences.setMockInitialValues({
        portablePlayerKey:
            '{"playerBackend":"mpv","volume":0.83,"debugStreamInfo":true}',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(
        readPortableMedia(prefs, 'en').containsKey('playerBackend'),
        false,
      );
      final next = readPortableMedia(prefs, 'en', extended: true);
      expect(next.containsKey('playerBackend'), false);
      expect(next['seekPreviewMode'], 'progressive');
      expect(next.containsKey('volume'), false);
      expect(next.containsKey('debugStreamInfo'), false);
    },
  );
}
