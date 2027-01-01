import 'dart:ui';

import '../../reader/novel_parser.dart';
import '../../reader/reader_document.dart';
import '../../reader/reader_translations.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import 'legacy_js_models.dart';
import 'legacy_js_parsers.dart';

typedef LegacyJsChapter = ({
  String href,
  String label,
  String? number,
  String volume,
  ReaderTranslation translation,
  AddonRating rating,
});
typedef LegacyJsReading = ({
  List<Uri> images,
  Map<int, Size> sizes,
  List<NovelBlock> blocks,
  List<String> paragraphs,
  Set<AddonRating> ratings,
});

String? _value(Object? raw, [int max = 4096]) =>
    raw is String && raw.trim().isNotEmpty && raw.length <= max
    ? raw.trim()
    : null;

AddonRating readerRating(Map data) =>
    AddonContentPolicy.rating(data['classification']);

bool readerAllows(AddonContentPolicy policy, Map data) =>
    !data.containsKey('classification') || policy.allows([readerRating(data)]);

bool validReaderMatch(LegacyJsSearchResult match, AddonContentPolicy policy) =>
    _value(match.href) != null &&
    _value(match.title, 300) != null &&
    readerAllows(policy, match.raw) &&
    (!match.raw.containsKey('artworkClassification') ||
        policy.allows([
          AddonContentPolicy.rating(match.raw['artworkClassification']),
        ]));

List<LegacyJsChapter> legacyJsChapters(Object? raw, AddonContentPolicy policy) {
  final payload = decodeLegacyJsPayload(raw);
  final chapters = payload is Map ? payload['chapters'] : payload;
  if (chapters is! List ||
      chapters.length > 5000 ||
      payload is Map && !readerAllows(policy, payload)) {
    throw const LegacyJsAddonException('Invalid or restricted chapter list.');
  }
  // An explicit label on the whole list still applies when a chapter omits
  // its own label or supplies a less restrictive one.
  final listRating = payload is Map
      ? readerRating(payload)
      : AddonRating.unknown;
  final seen = <String>{};
  final result = <LegacyJsChapter>[];
  for (final entry in chapters.whereType<Map>()) {
    final id = entry['href'] ?? entry['url'] ?? entry['id'];
    final href = _value(id is int ? id.toString() : id);
    if (href == null || !readerAllows(policy, entry)) {
      continue;
    }
    final number = _value(entry['number']?.toString(), 32);
    final label = _value(entry['title'] ?? entry['name'], 300) ?? number;
    if (label != null && seen.add(href)) {
      final rating = readerRating(entry);
      result.add((
        href: href,
        label: label,
        number: number,
        volume: _value(entry['volume']?.toString(), 32) ?? '',
        translation: readerTranslation(entry['language'], entry['translation']),
        rating: rating.index > listRating.index ? rating : listRating,
      ));
    }
  }
  if (chapters.isNotEmpty && result.isEmpty) {
    throw const LegacyJsAddonException('Invalid or restricted chapter list.');
  }
  return result;
}

final _chapterNumber = RegExp(r'^\d{1,8}(?:\.\d+)?$');

final _wholeChapter = RegExp(r'^\d{1,8}(?:\.0+)?$');

/// Never infer progress from a title or list position. Translations can
/// share one number, but numbering that restarts by volume is ambiguous.
int? legacyJsTrackerChapter(List<LegacyJsChapter> chapters, int index) =>
    legacyJsTrackerNumbers(chapters)[index];

List<int?> legacyJsTrackerNumbers(List<LegacyJsChapter> chapters) {
  int? number(LegacyJsChapter chapter) {
    final raw = chapter.number;
    if (raw == null || !_wholeChapter.hasMatch(raw)) return null;
    return int.parse(raw.split('.').first);
  }

  final numbers = <int?>[];
  final volumes = <int, String>{};
  for (final chapter in chapters) {
    final n = number(chapter);
    numbers.add(n == 0 ? null : n);
    if (n == null || n < 1) continue;
    if ((volumes[n] ??= chapter.volume) != chapter.volume) {
      return List.filled(chapters.length, null);
    }
  }
  return numbers;
}

/// Return missing whole chapter numbers in source order. Labels, volume
/// resets and extras such as 1.5 between 1 and 2 are not gaps.
({int first, int last})? legacyJsChapterGap(
  LegacyJsChapter before,
  LegacyJsChapter after,
) {
  final a = before.number, b = after.number;
  if (a == null ||
      b == null ||
      !_chapterNumber.hasMatch(a) ||
      !_chapterNumber.hasMatch(b)) {
    return null;
  }
  final start = double.parse(a), end = double.parse(b);
  if (end - start <= 1) return null;
  return (first: start.floor() + 1, last: end.ceil() - 1);
}

/// Only consider variants of the immediately adjacent chapter. A group with
/// several unfamiliar translations needs an explicit choice from the reader.
int? adjacentLegacyJsChapter(
  List<LegacyJsChapter> chapters,
  int index,
  int direction,
) {
  assert(direction == 1 || direction == -1);
  bool same(LegacyJsChapter a, LegacyJsChapter b) =>
      a.number != null && a.number == b.number && a.volume == b.volume;
  final current = chapters[index];
  int? first, match, fallback;
  var count = 0;
  for (
    int i = index + direction;
    i >= 0 && i < chapters.length;
    i += direction
  ) {
    final other = chapters[i];
    if (first == null) {
      if (same(current, other)) continue;
      final gap = direction > 0
          ? legacyJsChapterGap(current, other)
          : legacyJsChapterGap(other, current);
      if (gap != null) return null;
      first = i;
    } else if (!same(chapters[first], other)) {
      break;
    }
    final language = current.translation.language;
    final otherLanguage = other.translation.language;
    if (language.isNotEmpty &&
        otherLanguage.isNotEmpty &&
        language != otherLanguage) {
      continue;
    }
    fallback = i;
    count++;
    if ((language.isNotEmpty || current.translation.team.isNotEmpty) &&
        other.translation == current.translation) {
      // Two unnamed editions in the same language still need a choice.
      if (match != null) return null;
      match = i;
    }
  }
  return match ?? (count == 1 ? fallback : null);
}

const _invalid = LegacyJsAddonException('Invalid or restricted reader pages.');

LegacyJsReading legacyJsReading(
  Object? raw,
  LegacyJsAddonManifest manifest,
  AddonContentPolicy policy,
) {
  final payload = decodeLegacyJsPayload(raw);
  final ratings = <AddonRating>{};
  void check(Map data) {
    if (!readerAllows(policy, data)) throw _invalid;
    if (data.containsKey('classification')) ratings.add(readerRating(data));
    if (data.containsKey('artworkClassification')) {
      final rating = AddonContentPolicy.rating(data['artworkClassification']);
      if (!policy.allows([rating])) throw _invalid;
      ratings.add(rating);
    }
  }

  final extra = manifest.raw['pageHosts'];
  final hosts = {
    Uri.tryParse(manifest.baseUrl)?.host,
    if (extra is List) ...extra.whereType<String>().take(20),
  };

  final sizes = <int, Size>{};
  Uri resource(String value) {
    if (value.isEmpty || value.length > 4096 || value.contains('\\')) {
      throw _invalid;
    }
    final parsed = Uri.parse(value);
    final uri = addonHttpUri(
      parsed.hasScheme
          ? value
          : Uri.parse(manifest.baseUrl).resolveUri(parsed).toString(),
    );
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        !hosts.contains(uri.host) ||
        isLocalAddonHost(uri.host) ||
        !RegExp(r'^(?:[a-z0-9-]+\.)+[a-z]{2,63}$').hasMatch(uri.host)) {
      throw _invalid;
    }

    return uri;
  }

  if (payload is Map) {
    check(payload);
    final markup = payload['html'];
    if (markup is String && markup.length <= 500000) {
      try {
        final blocks = parseNovel(markup, (value) {
          try {
            return resource(value);
          } on Object {
            return null;
          }
        });
        if (blocks.isNotEmpty &&
            blocks.where((b) => b.image != null).length <= 500) {
          return (
            images: const <Uri>[],
            sizes: sizes,
            blocks: blocks,
            paragraphs: blocks.map((b) => b.text).toList(),
            ratings: ratings,
          );
        }
      } on FormatException {
        if (!payload.containsKey('paragraphs')) throw _invalid;
      }
    }
    if (payload.containsKey('paragraphs')) {
      final paragraphs = payload['paragraphs'];
      if (paragraphs is! List ||
          paragraphs.isEmpty ||
          paragraphs.length > 5000 ||
          paragraphs.any((p) => _value(p, 64000) == null) ||
          paragraphs.cast<String>().fold<int>(0, (n, p) => n + p.length) >
              500000) {
        throw _invalid;
      }
      return (
        images: const <Uri>[],
        sizes: sizes,
        blocks: paragraphs.cast<String>().map(NovelBlock.plain).toList(),
        paragraphs: paragraphs.cast<String>(),
        ratings: ratings,
      );
    }
  }
  final pages = payload is Map ? payload['pages'] : payload;
  if (pages is! List || pages.isEmpty || pages.length > 500) throw _invalid;
  final images = <Uri>[];
  for (final page in pages) {
    if (page is Map) check(page);
    final value = _value(page is Map ? page['url'] : page, 4096);
    if (value == null) throw _invalid;
    final uri = resource(value);
    if (page is Map) {
      final w = page['width'], h = page['height'];
      if (w is int && h is int && w > 0 && w <= 65535 && h > 0 && h <= 100000) {
        sizes[images.length] = Size(w.toDouble(), h.toDouble());
      }
    }
    images.add(uri);
  }
  return (
    images: images,
    sizes: sizes,
    blocks: const <NovelBlock>[],
    paragraphs: const <String>[],
    ratings: ratings,
  );
}
