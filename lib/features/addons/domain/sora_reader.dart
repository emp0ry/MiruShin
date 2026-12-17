import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import 'sora_models.dart';
import 'sora_parsers.dart';

typedef SoraChapter = ({
  String href,
  String label,
  String? number,
  AddonRating rating,
});
typedef SoraReading = ({
  List<Uri> images,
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

bool validReaderMatch(SoraSearchResult match, AddonContentPolicy policy) =>
    _value(match.href) != null &&
    _value(match.title, 300) != null &&
    readerAllows(policy, match.raw) &&
    (!match.raw.containsKey('artworkClassification') ||
        policy.allows([
          AddonContentPolicy.rating(match.raw['artworkClassification']),
        ]));

List<SoraChapter> soraChapters(Object? raw, AddonContentPolicy policy) {
  final payload = decodeSoraPayload(raw);
  final chapters = payload is Map ? payload['chapters'] : payload;
  if (chapters is! List ||
      chapters.length > 5000 ||
      payload is Map && !readerAllows(policy, payload)) {
    throw const SoraAddonException('Invalid or restricted chapter list.');
  }
  final seen = <String>{};
  final result = <SoraChapter>[];
  for (final entry in chapters.whereType<Map>()) {
    final id = entry['href'] ?? entry['url'] ?? entry['id'];
    final href = _value(id is int ? id.toString() : id);
    if (href == null || !readerAllows(policy, entry)) {
      continue;
    }
    final number = _value(entry['number']?.toString(), 32);
    final label = _value(entry['title'] ?? entry['name'], 300) ?? number;
    if (label != null && seen.add(href)) {
      result.add((
        href: href,
        label: label,
        number: number,
        rating: readerRating(entry),
      ));
    }
  }
  if (chapters.isNotEmpty && result.isEmpty) {
    throw const SoraAddonException('Invalid or restricted chapter list.');
  }
  return result;
}

const _invalid = SoraAddonException('Invalid or restricted reader pages.');

SoraReading soraReading(
  Object? raw,
  SoraAddonManifest manifest,
  AddonContentPolicy policy,
) {
  final payload = decodeSoraPayload(raw);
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

  if (payload is Map) {
    check(payload);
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
        paragraphs: paragraphs.cast<String>(),
        ratings: ratings,
      );
    }
  }
  final pages = payload is Map ? payload['pages'] : payload;
  if (pages is! List || pages.isEmpty || pages.length > 500) throw _invalid;
  final extra = manifest.raw['pageHosts'];
  final hosts = {
    Uri.tryParse(manifest.baseUrl)?.host,
    if (extra is List) ...extra.whereType<String>().take(20),
  };
  final images = <Uri>[];
  for (final page in pages) {
    if (page is Map) check(page);
    final value = _value(page is Map ? page['url'] : page, 4096);
    if (value == null) throw _invalid;
    final uri = addonHttpUri(value);
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        !hosts.contains(uri.host) ||
        isLocalAddonHost(uri.host) ||
        !RegExp(r'^(?:[a-z0-9-]+\.)+[a-z]{2,63}$').hasMatch(uri.host)) {
      throw _invalid;
    }
    images.add(uri);
  }
  return (images: images, paragraphs: const <String>[], ratings: ratings);
}
