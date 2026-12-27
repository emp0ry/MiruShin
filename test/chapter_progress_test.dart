import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/domain/chapter_progress.dart';

void main() {
  ChapterProgress project(
    List<int?> numbers, {
    int chapters = 0,
    int volumes = 0,
    List<int?>? groups,
    Set<int> done = const {},
    int? saved,
    Set<int> gaps = const {},
  }) => chapterProgress(
    [
      for (final (i, number) in numbers.indexed)
        (number: number, volume: groups?[i], done: done.contains(i)),
    ],
    progress: chapters,
    volumes: volumes,
    checkpoint: saved,
    next: (i) => i + 1 < numbers.length && !gaps.contains(i) ? i + 1 : null,
  );

  test('a restart within a volume requires explicit global numbers', () {
    expect(
      sourceChapterNumbers([
        {'volume': 1, 'number': 1},
        {'volume': 1, 'number': 2},
        {'volume': 2, 'number': 1},
        {'volume': 2, 'number': 2},
        {'volume': 2, 'number': 3},
        {'volume': 2, 'number': 4, 'trackerChapter': 6},
      ]),
      [null, null, null, null, null, 6],
    );
    expect(
      sourceChapterNumbers([
        {'number': 1.0},
        {'number': 1.5},
        {'number': 2},
        {'number': 2},
      ]),
      [1, null, null, null],
    );
  });

  test('precise chapter counts outrank volumes and stale checkpoints', () {
    final p = project(
      [1, 2, 3, 4],
      groups: [1, 1, 2, 2],
      chapters: 3,
      volumes: 2,
      saved: 0,
    );
    expect(p.read, {0, 1, 2});
    expect(p.resume, 3);
    expect(project([1, 2, 3], chapters: 3, saved: 2).resume, isNull);
  });

  test(
    'volume progress needs explicit membership, including local numbering',
    () {
      final p = project(
        [null, null, null, null],
        groups: [1, 1, 2, 2],
        volumes: 1,
      );
      expect(p.read, {0, 1});
      expect(p.resume, 2);
      expect(project([1, 2, 3, 4], volumes: 1).resume, isNull);
      expect(project([1, 2], volumes: 1).read, isEmpty);
    },
  );

  test(
    'an exact in-progress extra wins, then local completion follows adjacency',
    () {
      final partial = project([1, 2, null, 3], chapters: 1, saved: 2);
      expect(partial.resume, 2);
      final done = project([1, 2, null, 3], chapters: 1, saved: 2, done: {2});
      expect(done.read, {0, 2});
      expect(done.resume, 3);
      expect(
        project([1, 2, null, 4], saved: 2, done: {2}, gaps: {2}).resume,
        isNull,
      );
    },
  );

  test('never choose an arbitrary translation, gap or list offset', () {
    expect(project([1, 2, 2, 3], chapters: 1).resume, isNull);
    expect(project([1, 2, 2, 3], chapters: 1, saved: 2).resume, 2);
    expect(
      project([1, 107, 108], chapters: 1, saved: 0, gaps: {0}).resume,
      isNull,
    );
    expect(project([null, null, null], chapters: 1).resume, isNull);
    expect(project([1, 2, 3]).resume, isNull);
    expect(positiveChapterNumber('1.5'), isNull);
    expect(positiveChapterNumber('0'), isNull);
  });
}
