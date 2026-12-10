import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import 'addon_capabilities.dart';
import 'universal_addons.dart';

Future<List<Uri>> addonChapterPages(
  AddonLibrary library,
  AddonMedia media,
  String chapter, {
  bool refresh = false,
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
  if (result['chapterId'] != chapter ||
      urls is! List ||
      urls.isEmpty ||
      urls.length > 500 ||
      !library.allows([
        media.rating,
        AddonContentPolicy.rating(result['classification']),
      ])) {
    throw const AddonException(
      'The addon returned invalid or restricted reader pages.',
    );
  }
  return [
    for (final page in urls)
      if (page is AddonJson && addonText(page['url'], max: 8192) != null)
        library.addon.mediaUrl(addonText(page['url'], max: 8192)!)
      else
        throw const AddonException(
          'The addon returned a reader page without a URL.',
        ),
  ];
}
