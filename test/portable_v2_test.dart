import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences prefs;
  late PortableJournal journal;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    journal = PortableJournal(prefs, 'fixture')..useServerVersion(2);
    await journal.persist();
  });
  const first = 'r.mal.manga.31';
  const rewind = (season: 0, part: 11.5, offset: 1);
  const next = 'r.anilist.anime.1';
  test(
    '100 active points retain a rewind and survive restart and JSON order changes',
    () async {
      final order = [first, for (int i = 99; i >= 1; i--) 'r.tmdb.series.$i'];
      final remote = {for (final key in order.reversed) key: '0/11.5/42'};
      await journal.accept(remote, 3, {}, {}, recent: order);
      await journal.checkpoint(first, rewind);
      await journal.checkpoint(next, (season: 0, part: 4.5, offset: 80));
      final restored = PortableJournal(prefs, 'fixture')..restore();
      expect(restored.expanded, isTrue);
      expect(restored.view.length, 100);
      expect(restored.resume(first), rewind);
      expect(restored.resume('r.tmdb.series.99'), isNull);
      final patch = restored.changes(remote, 3);
      expect(patch, {first: '0/11.5/1', next: '0/4.5/80'});
      expect(restored.activityFor(patch), [first, next]);
      expect(() => restored.useServerVersion(null), throwsStateError);
      expect(
        restored.activityFor(restored.changes({...remote, first: '0/10/0'}, 4)),
        [next],
      );
      expect(restored.conflict, isTrue);
    },
  );
  test(
    'offline history stays bounded, preserves edits and does not emit phantom deletions',
    () async {
      for (int i = 1; i <= 100; i++) {
        await journal.checkpoint('r.tmdb.series.$i', (
          season: 1,
          part: 2.5,
          offset: 42,
        ));
      }
      await journal.checkpoint('r.tmdb.series.1', rewind);
      await journal.checkpoint(first, rewind);
      expect(journal.pending.length, 100);
      expect(journal.resume('r.tmdb.series.1'), rewind);
      expect(journal.pending.containsKey('r.tmdb.series.2'), isFalse);
      final patch = journal.changes({}, 0);
      final activity = journal.activityFor(patch);
      expect(activity.last, first);
      expect(utf8.encode(jsonEncode(patch)).length, lessThan(4096));
      expect(activity.length, 100);
      await journal.checkpoint(first, null);
      await journal.accept(patch, 1, patch, {}, recent: activity);
      expect(journal.changes(patch, 1), {first: null});
      expect(journal.activityFor(journal.pending), isEmpty);
    },
  );
  test(
    'invalid chronology cannot replace accepted points or lose the outbox',
    () async {
      await journal.checkpoint(first, rewind);
      for (final order in [
        null,
        [next],
        [first, first],
      ]) {
        await expectLater(
          journal.accept(
            journal.pending,
            1,
            journal.pending,
            {},
            recent: order,
          ),
          throwsFormatException,
        );
        expect(journal.revision, 0);
        expect(journal.dirty, isTrue);
      }
      expect((PortableJournal(prefs, 'other')..restore()).enabled, isFalse);
    },
  );
}
