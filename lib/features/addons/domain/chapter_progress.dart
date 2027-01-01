/// Only explicit source metadata is eligible. Labels and row numbers aren't
/// portable across editions. This projection is never used for tracker writes.
typedef ChapterProgressKey = ({int? number, int? volume, bool done});

typedef ChapterProgress = ({Set<int> read, int? resume});

ChapterProgress chapterProgress(
  List<ChapterProgressKey> chapters, {
  required int progress,
  required int volumes,
  required int? checkpoint,
  required int? Function(int) next,
}) {
  final read = <int>{};
  for (final (index, chapter) in chapters.indexed) {
    final number = chapter.number;
    final volume = chapter.volume;
    // Chapter progress is more precise than the volume count. Never convert
    // volumes into chapter numbers or guess how many chapters a volume has.
    final tracked = progress > 0 && number != null
        ? number <= progress
        : volume != null && volume <= volumes;
    if (chapter.done || tracked) read.add(index);
  }

  // Preserve a partial page in this edition, even on an unnumbered extra.
  if (checkpoint != null && !read.contains(checkpoint)) {
    return (read: read, resume: checkpoint);
  }
  int? after(int index) {
    // Follow the source's safe adjacency (gaps and translations included).
    final seen = <int>{index};
    for (var i = next(index); i != null && seen.add(i); i = next(i)) {
      if (!read.contains(i)) return i;
    }
    return null;
  }

  if (checkpoint != null &&
      (chapters[checkpoint].done || chapters[checkpoint].number == progress)) {
    final candidate = after(checkpoint);
    if (candidate != null) return (read: read, resume: candidate);
  }
  if (progress > 0) {
    final matches = chapters.indexed.where((e) => e.$2.number == progress + 1);
    if (matches.length == 1) {
      final index = matches.single.$1;
      return (read: read, resume: read.contains(index) ? after(index) : index);
    }
  }
  if (volumes > 0 &&
      (progress == 0 || !chapters.any((c) => c.number != null))) {
    final index = chapters.indexWhere((c) => c.volume == volumes + 1);
    if (index >= 0) {
      final first = chapters[index];
      if (first.number != null &&
          chapters
                  .where(
                    (c) => c.volume == first.volume && c.number == first.number,
                  )
                  .length ==
              1) {
        return (
          read: read,
          resume: read.contains(index) ? after(index) : index,
        );
      }
      // Volume-local numbers may restart. Require an unambiguous boundary.
      if (index > 0 && chapters[index - 1].volume == volumes) {
        return (read: read, resume: after(index - 1));
      }
    }
  }
  final last = chapters.lastIndexWhere((c) => c.done);
  return (read: read, resume: last < 0 ? null : after(last));
}

/// If a source restarts numbering in each volume, even unique numbers
/// in the last volume are not global chapter numbers.
List<int?> sourceChapterNumbers(List<Map<String, dynamic>> source) {
  final volumes = <int, String>{};
  var restarts = false;
  for (final row in source) {
    final number = positiveChapterNumber(row['number']);
    if (number == null) continue;
    final volume = row['volume']?.toString() ?? '';
    if ((volumes[number] ??= volume) != volume) restarts = true;
  }
  final counts = <int, int>{};
  final numbers = [
    for (final row in source)
      positiveChapterNumber(
        row['trackerChapter'] ?? (restarts ? null : row['number']),
      ),
  ];
  for (final n in numbers.nonNulls) {
    counts[n] = (counts[n] ?? 0) + 1;
  }
  return [for (final n in numbers) counts[n] == 1 ? n : null];
}

/// Callers have already checked source order, availability and edition.
/// A new volume may restart at chapter 1, even after a long previous volume.
bool adjacentChapterNumbers(
  num? current,
  num? target,
  int step, {
  required int? volume,
  required int? targetVolume,
}) {
  if (volume != null && targetVolume != null && volume != targetVolume) {
    if (targetVolume != volume + step) return false;
    final first = step > 0 ? target : current;
    if (first != null && first >= 0 && first <= 1) return true;
  }
  if (current == null || target == null) return true;
  final delta = (target - current) * step;
  return delta > 0 && delta <= 1;
}

int? positiveChapterNumber(Object? value) {
  if (value is double &&
      value.isFinite &&
      value == value.truncateToDouble() &&
      value > 0) {
    return value.toInt();
  }
  final n = int.tryParse('$value');
  return n != null && n > 0 ? n : null;
}
