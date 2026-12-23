import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/mirushin_id/application/portable_choice.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'r.mal.anime.42';

PortableChoice _choice({
  int minute = 29800000,
  double number = 4,
  int percent = 40,
  String voiceover = 'Studio B',
  String quality = '1080p',
}) => PortableChoice(
  minute: minute,
  addon: choiceHint('addon'),
  title: choiceHint('title'),
  entry: choiceHint('entry'),
  stream: choiceHint('stream'),
  number: number,
  percent: percent,
  quality: quality,
  voiceover: voiceover,
);

void main() {
  test('a choice survives the way there and back', () {
    for (final choice in [
      _choice(),
      _choice(number: 12.5, voiceover: 'Студия / ТВ', quality: 'auto'),
      _choice(voiceover: '', quality: ''),
      const PortableChoice(minute: 29800000, addon: '0123456789ab'),
    ]) {
      final copy = PortableChoice.parse(choice.value)!;
      expect(copy.sameAs(choice), isTrue);
      expect((copy.minute, copy.percent), (choice.minute, choice.percent));
    }
  });

  test('nothing the server would refuse is sent', () {
    // What cannot be shortened safely is left out.
    for (final name in ['a' * 41, '声' * 40, 'https://example.test', 'a\nb']) {
      expect(
        PortableChoice.parse(_choice(voiceover: name).value)!.voiceover,
        '',
      );
    }
    expect(PortableChoice.parse(_choice(quality: '4K HDR').value)!.quality, '');
    expect(_choice(number: -1).value, isNull);
    expect(_choice(number: 1e30).value, isNull);
    expect(_choice(minute: 5).value, isNull);
    expect(const PortableChoice(minute: 29800000, addon: 'demo').value, isNull);
    for (final value in [
      null,
      7,
      '',
      'https://example.test',
      '${_choice().value}\n',
    ]) {
      expect(PortableChoice.parse(value), isNull);
    }
  });

  test('the app and the server agree on the shape and the limit', () {
    final sql = File(
      'supabase/migrations/20261223200000_portable_choices.sql',
    ).readAsStringSync();
    final server = RegExp(r"~ '(\^\[0-9\]\{8\}.*\$)'").firstMatch(sql)![1]!;
    final pattern = RegExp(
      server.replaceAll('[^[:cntrl:]]', r'[^\x00-\x1f\x7f]'),
      unicode: true,
    );
    for (final choice in [
      _choice(),
      _choice(number: 9999999.5, percent: 100, voiceover: 'ж' * 40),
      const PortableChoice(minute: 29800000, addon: '0123456789ab'),
    ]) {
      final value = choice.value!;
      expect(value, matches(pattern));
      expect(utf8.encode(value).length, lessThanOrEqualTo(190));
    }
    expect(sql, contains('count(*) <= ${PortableChoice.limit}'));
    expect(sql, contains('offset ${PortableChoice.limit})'));
  });

  group('PortableJournal', () {
    late SharedPreferences prefs;
    late PortableJournal journal;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      journal = PortableJournal(prefs, 'me')..useServerVersion(2);
      await journal.persist();
    });

    test('sends a choice next to its position and restores both', () async {
      expect(await journal.saveChoice(_key, _choice()), isTrue);
      await journal.checkpoint(_key, (season: 1, part: 4, offset: 600));
      final patch = journal.changes({}, 0);
      expect(patch, {'c.mal.anime.42': _choice().value, _key: '1/4/600'});
      expect(journal.activityFor(patch), [_key]);
      await journal.accept(patch, 1, patch, {}, recent: [_key]);
      final restored = PortableJournal(prefs, 'me')..restore();
      expect(restored.choices.keys, [_key]);
      expect(restored.choice(_key)!.voiceover, 'Studio B');
      expect(restored.dirty, isFalse);
    });

    test('only a real change asks for a write', () async {
      await journal.saveChoice(_key, _choice());
      Future<bool> save(PortableChoice choice) =>
          journal.saveChoice(_key, choice);
      expect(await save(_choice()), isFalse);
      expect(await save(_choice(minute: 29800001, percent: 60)), isFalse);
      expect(journal.choice(_key)!.percent, 60);
      expect(await save(_choice(minute: 29800002, percent: 100)), isTrue);
      expect(await save(_choice(minute: 29800003, number: 5)), isTrue);
      expect(await save(_choice(minute: 29800004, quality: '720p')), isTrue);
      expect(await journal.saveChoice('r.imdb.anime.1', _choice()), isFalse);
      expect(await journal.saveChoice(null, _choice()), isFalse);
    });

    test('a saved position moves the place of its own episode', () async {
      final now = DateTime.utc(2026, 12, 23, 12);
      await withClock(Clock.fixed(now), () async {
        await journal.saveChoice(_key, _choice(percent: 0));
        await journal.checkpoint(
          _key,
          (season: 1, part: 4, offset: 600),
          place: (season: 1, number: 4, progress: .509),
        );
        expect(journal.choice(_key)!.percent, 50);
        expect(journal.choice(_key)!.time.toUtc(), now);
        await journal.checkpoint(
          _key,
          (season: 1, part: 5, offset: 10),
          place: (season: 1, number: 5, progress: .1),
        );
        expect(journal.choice(_key)!.percent, 50);
        // Opened again: the place is known from before.
        await journal.saveChoice(_key, _choice(minute: 29800009, percent: 0));
        expect(journal.choice(_key)!.percent, 50);
        expect(
          await journal.checkpoint(
            _key,
            null,
            place: (season: 1, number: 4, progress: 1),
          ),
          isTrue,
        );
        expect(journal.choice(_key)!.percent, 100);
        expect(journal.resume(_key), isNull);
      });
    });

    test('the later device wins without a conflict', () async {
      const key = 'c.mal.anime.42';
      final old = {key: _choice(minute: 29800001).value};
      await journal.accept(old, 1, {}, {}, recent: []);
      await journal.saveChoice(_key, _choice(minute: 29800005, number: 5));
      final mine = journal.pending[key];
      final earlier = {key: _choice(minute: 29800003, number: 7).value};
      final later = {key: _choice(minute: 29800009, number: 9).value};
      expect(journal.changes(earlier, 2), {key: mine});
      expect(journal.changes(later, 2), isEmpty);
      expect(journal.conflict, isFalse);
      await journal.accept(later, 2, journal.pending, {}, recent: []);
      expect(journal.choice(_key)!.number, 9);
      expect(journal.dirty, isFalse);
    });

    test('offline choices stay within the limit of the server', () async {
      for (var i = 1; i <= 60; i++) {
        await journal.saveChoice(
          'r.tmdb.series.$i',
          _choice(minute: 29800000 + i, voiceover: 'ж' * 40),
        );
      }
      final patch = journal.changes({}, 0);
      expect(patch.length, PortableChoice.limit);
      expect(patch, isNot(contains('c.tmdb.series.20')));
      expect(patch, contains('c.tmdb.series.21'));
      expect(utf8.encode(jsonEncode(patch)).length, lessThan(10240));
    });

    test('a removed choice is removed everywhere', () async {
      await journal.saveChoice(_key, _choice());
      final sent = journal.pending;
      // Removed while the first upload is still on its way.
      await journal.saveChoice(_key, null);
      expect(journal.pending, isEmpty);
      await journal.accept(sent, 1, sent, {}, recent: []);
      expect(journal.changes(sent, 1), {'c.mal.anime.42': null});
      expect(journal.choice(_key), isNull);
    });
  });
}
