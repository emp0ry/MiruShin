import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });
  test(
    'upgrading a journal preserves remote preferences on first exposure',
    () async {
      final j = PortableJournal(prefs, 'upgrade');
      await j.accept(
        {'titleLanguage': 'NATIVE', 'seekPreviewMode': 'onDemand'},
        2,
        {},
        {'language': 'ja'},
      );
      j.capture({
        'language': 'ja',
        'titleLanguage': 'ENGLISH',
        'seekPreviewMode': 'progressive',
      });
      expect(j.dirty, isFalse);
      j.capture({
        'language': 'ja',
        'titleLanguage': 'RUSSIAN',
        'seekPreviewMode': 'progressive',
      });
      expect(j.pending, {'titleLanguage': 'RUSSIAN'});
    },
  );
  test(
    'first download adopts existing preferences without a conflict',
    () async {
      final journal = PortableJournal(prefs, 'new');
      await journal.persist();
      journal.capture({'playbackSpeed': 1.0, 'language': 'system'});
      const cloud = {'playbackSpeed': 1.75, 'language': 'en'};
      expect(journal.changes(cloud, 3), isEmpty);
      expect(journal.conflict, isFalse);
      await journal.accept(cloud, 3, journal.pending, cloud);
      journal.capture({...cloud, 'playbackSpeed': 1.5});
      expect(journal.changes({...cloud, 'playbackSpeed': 2}, 4), isEmpty);
      expect(journal.conflict, isTrue);
    },
  );

  test(
    'old offline player edits drop the decoder and repair opacity',
    () async {
      final old = PortableJournal(prefs, 'upgrade');
      await old.persist();
      old.capture({
        'playerBackend': 'mpv',
        'subtitleBackgroundOpacity': 0.5800000000000001,
        'playbackSpeed': 1.5,
      });
      await old.persist();
      final restored = PortableJournal(prefs, 'upgrade')..restore();
      restored.capture({
        'subtitleBackgroundOpacity': 0.58,
        'playbackSpeed': 1.5,
      });
      expect(restored.changes({}, 0), {
        'subtitleBackgroundOpacity': 0.58,
        'playbackSpeed': 1.5,
      });
    },
  );

  test('exact provider namespaces and fractional parts exclude URLs', () {
    expect(
      resumeKey(MediaType.anime, {'mal': '1', 'anilist': '2'}),
      'r.mal.anime.1',
    );
    expect(resumeKey(MediaType.manga, {'mal': '1'}), 'r.mal.manga.1');
    expect(resumeKey(MediaType.series, {'tmdb': '12'}), 'r.tmdb.series.12');
    expect(
      resumeKey(MediaType.movie, {'tmdb': 'https://example.test'}),
      isNull,
    );
    expect(parseResume('0/10.5/9'), (season: 0, part: 10.5, offset: 9));
    expect(parseResume('0/10.5/9?token=fixture'), isNull);
  });
  test(
    'pending edits survive a restart and are isolated from a new owner',
    () async {
      final a = PortableJournal(prefs, 'a');
      const k = 'r.mal.manga.1';
      expect(await a.checkpoint(k, (season: 0, part: 10.5, offset: 6)), false);
      await a.persist();
      await a.checkpoint(k, (season: 0, part: 10.5, offset: 6));
      final restart = PortableJournal(prefs, 'a')..restore();
      expect(restart.dirty, true);
      expect(restart.resume(k)?.part, 10.5);
      expect((PortableJournal(prefs, 'b')..restore()).view, isEmpty);
      final sent = restart.pending;
      await restart.checkpoint(k, (season: 0, part: 10.5, offset: 1));
      await restart.accept(sent, 1, sent, {});
      expect(restart.changes(sent, 1), {k: '0/10.5/1'});
      await restart.accept({k: '0/10.5/1'}, 2, restart.pending, {});
      await restart.checkpoint(k, null);
      expect(restart.changes({k: '0/10.5/1'}, 2), {k: null});
      await restart.disable();
      expect((PortableJournal(prefs, 'a')..restore()).view, isEmpty);
    },
  );
  test(
    'two clients merge independent changes and respect a concurrent rewind or deletion',
    () async {
      const k = 'r.tmdb.series.3';
      final a = PortableJournal(prefs, 'a');
      await a.persist();
      const before = {'language': 'en', 'reader': 'source', k: '2/3/70'};
      await a.accept(before, 1, {}, {'language': 'en', 'reader': 'source'});
      a.capture({'language': 'ja', 'reader': 'rightToLeft'});
      await a.checkpoint(k, (season: 2, part: 3, offset: 130));
      expect(a.changes({...before, 'language': 'ru', k: '2/3/12'}, 2), {
        'reader': 'rightToLeft',
      });
      expect(a.conflict, true);
      expect(a.changes({'reader': 'source', 'language': 'en'}, 2), {
        'language': 'ja',
        'reader': 'rightToLeft',
      });
      expect(a.changes({...before, 'language': 'ru'}, 2), {
        'reader': 'rightToLeft',
        k: '2/3/130',
      });
    },
  );
  test(
    'bounded outbox excludes personal manifest configuration and hardware fields',
    () async {
      final a = PortableJournal(prefs, 'a');
      await a.persist();
      for (int i = 1; i <= 36; i++) {
        await a.checkpoint('r.tmdb.movie.$i', (
          season: 1,
          part: 1,
          offset: 1337,
        ));
      }
      expect(a.pending.length, 16);
      final addons = addonFingerprints(
        jsonEncode({
          'version': 1,
          'addons': [
            for (int i = 1; i <= 24; i++)
              {
                'manifest': {'id': 'org.demo.$i'},
                'url': 'https://demo.example/private-token/$i/manifest.json',
                'enabled': i.isEven,
              },
          ],
        }),
      );
      expect(addons.length, 12);
      final json = jsonEncode({
        ...a.pending,
        ...readPortableMedia(prefs, 'ru'),
        ...addons,
      });
      expect(json, isNot(contains('private-token')));
      expect(json, isNot(contains('org.demo')));
      expect(json, isNot(contains('Backend')));
      expect(utf8.encode(json).length, lessThan(4096));
    },
  );
}
