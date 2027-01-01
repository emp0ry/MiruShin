import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import 'addon_capabilities.dart';
import 'universal_addons.dart';

num? addonChapterNumber(AddonJson row) {
  final raw = row['number'] ?? row['trackerChapter'];
  return raw is num ? raw : double.tryParse('$raw');
}

/// Only unique numbers can be compared with a tracker, even when the
/// user has downloaded a single translation.
double? portableChapterNumber(AddonJson chapter, List<AddonJson> all) {
  final n = addonChapterNumber(chapter);
  if (n == null ||
      !n.isFinite ||
      n < 0 ||
      all.where((row) => addonChapterNumber(row) == n).length != 1) {
    return null;
  }
  return n.toDouble();
}

Future<List<Uri>> addonChapterPages(
  AddonLibrary library,
  AddonMedia media,
  String chapter, {
  bool refresh = false,
  bool verifiedLibraryTitle = false,
  void Function(Set<AddonRating>)? onClassifications,
}) async {
  if (!library.addon.canRead(media.type)) {
    throw const AddonException(
      'This addon does not support reading this title.',
    );
  }
  final result = await library.resource(
    'pages',
    media.type,
    chapter,
    extended: true,
    refresh: refresh,
  );
  final urls = result['pages'];
  final labels = [
    media.rating,
    AddonContentPolicy.rating(result['classification']),
  ];
  if (result['chapterId'] != chapter ||
      urls is! List ||
      urls.isEmpty ||
      urls.length > 500 ||
      !(verifiedLibraryTitle
          ? library.policy.allowsTransport(labels)
          : library.allows(labels))) {
    throw const AddonException(
      'The addon returned invalid or restricted reader pages.',
    );
  }
  final resolved = [
    for (final page in urls)
      if (page is AddonJson &&
          (!page.containsKey('artworkClassification') ||
              library.policy.allows([
                AddonContentPolicy.rating(page['artworkClassification']),
              ])) &&
          addonText(page['url'], max: 8192) != null)
        library.addon.mediaUrl(addonText(page['url'], max: 8192)!)
      else
        throw const AddonException(
          'The addon returned an invalid or restricted reader page.',
        ),
  ];
  onClassifications?.call({
    if (AddonContentPolicy.rating(result['classification']) case final rating
        when rating != AddonRating.unknown)
      rating,
    for (final page in urls.whereType<AddonJson>())
      for (final field in ['classification', 'artworkClassification'])
        if (AddonContentPolicy.rating(page[field]) case final rating
            when rating != AddonRating.unknown)
          rating,
  });
  return resolved;
}
