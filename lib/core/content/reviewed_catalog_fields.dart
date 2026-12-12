import '../../shared/models/media_item.dart';

class ReviewedCatalogArtwork {
  const ReviewedCatalogArtwork({
    required this.url,
    required this.sha256,
    required this.sensitive,
  });

  final String url;
  final String sha256;
  final bool sensitive;
}

/// Editorial text and individual images reviewed independently of a provider's
/// classification of the work. These records cannot grant source access.
class ReviewedCatalogFields {
  const ReviewedCatalogFields({required this.synopsis, this.poster});

  final String synopsis;
  final ReviewedCatalogArtwork? poster;

  static ReviewedCatalogFields? forMedia(MediaItem media) {
    final ids = media.externalIds;
    final anilist = ids['anilist'];
    if (media.type != MediaType.anime ||
        media.sourceProvider != 'AniList' ||
        media.id != 'anilist:$anilist' ||
        ids['anilist_is_adult'] != 'true') {
      return null;
    }
    return _anime[anilist];
  }

  static const _anime = {
    // https://anilist.co/anime/8861
    '8861': ReviewedCatalogFields(
      synopsis:
          'After losing their parents, siblings Haruka and Sora return '
          'to their grandparents’ rural town, where Haruka reconnects with '
          'childhood friends.',
      poster: ReviewedCatalogArtwork(
        url:
            'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/'
            'bx8861-DZKseZpdtBwp.jpg',
        sha256:
            '5428b0fed392584752e973966cf3b2afa437912c0331ca0ab1dd529ae9e6dd14',
        sensitive: false,
      ),
    ),
    // https://anilist.co/anime/110270
    '110270': ReviewedCatalogFields(
      synopsis:
          'A group of adventurers publishes reviews of adult '
          'establishments in a fantasy world. Their differing opinions draw '
          'attention from the communities they visit.',
    ),
  };
}
