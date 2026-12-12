import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html;

import '../../shared/models/media_item.dart';
import 'distribution_profile.dart';
import 'reviewed_catalog_fields.dart';

enum ContentRating {
  unknown,
  general,
  teen,
  mature,
  sexualized,
  adult,
  explicit,
  prohibited,
}

enum ArtworkVisibility { normal, blurred, placeholder }

class ContentSafetyPolicy {
  const ContentSafetyPolicy({
    this.storeEdition = false,
    this.distribution = DistributionProfile.current,
    this.knownMinor = false,
    this.adultEligible = false,
    this.deviceAdultConfirmed = false,
    this.deviceAdultOptIn = false,
    this.tmdbAdultOptIn = false,
    this.aniListAdultOptIn = false,
    this.showMature = true,
    this.blurSensitiveArtwork = true,
  });

  static const current = ContentSafetyPolicy();

  final bool storeEdition;
  final DistributionProfile distribution;
  final bool knownMinor;
  final bool adultEligible;
  final bool deviceAdultConfirmed;
  final bool deviceAdultOptIn;
  final bool tmdbAdultOptIn;
  final bool aniListAdultOptIn;
  final bool showMature;
  final bool blurSensitiveArtwork;

  Object get _configuration => (
    storeEdition,
    distribution,
    knownMinor,
    adultEligible,
    deviceAdultConfirmed,
    deviceAdultOptIn,
    tmdbAdultOptIn,
    aniListAdultOptIn,
    showMature,
    blurSensitiveArtwork,
  );

  @override
  bool operator ==(Object other) =>
      other is ContentSafetyPolicy && _configuration == other._configuration;

  @override
  int get hashCode => _configuration.hashCode;

  bool get allowsMature =>
      showMature &&
      !storeEdition &&
      !knownMinor &&
      distribution.allowsOrdinaryMature;
  bool get allowsNeutralAdultMetadata =>
      !storeEdition && !knownMinor && distribution.allowsNeutralAdultMetadata;

  bool get allowsAdultCatalog =>
      !storeEdition &&
      !knownMinor &&
      distribution.allowsAdultDesignatedCatalog &&
      adultEligible;
  bool get allowsAniListAdultPreference =>
      allowsNeutralAdultMetadata && (adultEligible || deviceAdultConfirmed);
  bool get allowsTmdbAdult =>
      allowsNeutralAdultMetadata && adultEligible && tmdbAdultOptIn;
  bool get allowsAniListAdult =>
      allowsAniListAdultPreference && aniListAdultOptIn;
  bool get allowsMalGrayMetadata =>
      allowsNeutralAdultMetadata &&
      (adultEligible && tmdbAdultOptIn ||
          deviceAdultConfirmed && deviceAdultOptIn);
  bool get allowsSensitiveArtwork =>
      allowsNeutralAdultMetadata && (adultEligible || deviceAdultConfirmed);

  bool allowsAddonClaim(ContentRating rating) => switch (rating) {
    ContentRating.general || ContentRating.teen => true,
    ContentRating.mature => allowsMature,
    ContentRating.sexualized => allowsAdultCatalog,
    _ => false,
  };

  static Map<String, ContentRating> _classifications(MediaItem media) {
    final ids = media.externalIds;
    return {
      'tmdb': classifyTmdb(ids['tmdb_adult'], ids['tmdb_certification']),
      'anilist': classifyAniList(ids['anilist_is_adult']),
      'mal': classifyMal(ids['mal_nsfw'], ids['mal_rating']),
      'shikimori': classifyShikimori(ids['shikimori_rating']),
      if (media.sourceProvider == 'Local file') 'local': ContentRating.general,
    };
  }

  bool allowsMedia(MediaItem media) {
    final classifications = _classifications(media);
    final genre = classifyGenres(media.genres);
    if (genre == ContentRating.explicit ||
        (genre == ContentRating.sexualized &&
            !allowsAddonClaim(genre) &&
            _reviewedAdultFields(media) == null)) {
      return false;
    }
    var classified = false;
    for (final MapEntry(:key, :value) in classifications.entries) {
      if (value == ContentRating.unknown) continue;
      classified = true;
      if (value == ContentRating.adult) {
        if (!(switch (key) {
          'tmdb' => allowsTmdbAdult,
          'anilist' => allowsAniListAdult,
          'mal' => allowsMalGrayMetadata,
          _ => false,
        })) {
          return false;
        }
      } else if (!allowsAddonClaim(value)) {
        return false;
      }
    }
    return classified;
  }

  bool isMetadataOnly(MediaItem media) => _neutralRecord(media);

  bool allowsSources(MediaItem media) =>
      allowsMedia(media) && !isMetadataOnly(media);

  bool allowsClassifiedUserVideo(MediaItem media) =>
      distribution.allowsClassifiedUserVideo &&
      adultEligible &&
      media.type != MediaType.manga &&
      isMetadataOnly(media) &&
      (classifyGenres(media.genres) != ContentRating.sexualized ||
          allowsAdultCatalog) &&
      allowsMedia(media);

  bool allowsClassifiedVideoRating(ContentRating rating) =>
      (rating == ContentRating.general ||
          rating == ContentRating.teen ||
          rating == ContentRating.mature) &&
      allowsAddonClaim(rating);

  bool allowsRecordedSource(MediaItem media) {
    final labels = media.externalIds['addon_source_ratings'];
    if (labels != null &&
        !labels
            .split(',')
            .every(
              (label) => ContentRating.values.any(
                (rating) => rating.name == label && allowsAddonClaim(rating),
              ),
            )) {
      return false;
    }
    if (_classifications(
          media,
        ).values.any((rating) => rating != ContentRating.unknown) ||
        classifyGenres(media.genres) != ContentRating.unknown) {
      return allowsSources(media);
    }
    return labels != null || allowsMature;
  }

  bool requiresLivePlaybackPolicy(MediaItem media) =>
      _classifications(
        media,
      ).values.any((rating) => rating.index >= ContentRating.mature.index) ||
      classifyGenres(media.genres) == ContentRating.sexualized;

  bool _neutralRecord(MediaItem media) =>
      _classifications(media).containsValue(ContentRating.adult);

  ReviewedCatalogFields? _reviewedAdultFields(MediaItem media) =>
      distribution.showsExtendedAdultDetails && allowsAniListAdult
      ? ReviewedCatalogFields.forMedia(media)
      : null;

  /// A reviewed poster is delivered only to a renderer that verifies its bytes.
  /// Keep the raw URL out of shared artwork and full-screen presentation.
  ReviewedCatalogArtwork? reviewedPosterFor(MediaItem media) {
    final poster = _reviewedAdultFields(media)?.poster;
    final ids = media.externalIds;
    if (poster == null ||
        media.posterUrl != poster.url ||
        !allowsMedia(media) ||
        (poster.sensitive && !allowsSensitiveArtwork) ||
        _blockedField(_code(ids['artwork_classification'])) ||
        _blockedField(_code(ids['poster_classification']))) {
      return null;
    }
    return poster;
  }

  bool allowsRecommendation(MediaItem media) =>
      allowsMedia(media) &&
      !_neutralRecord(media) &&
      classifyGenres(media.genres) != ContentRating.sexualized;

  ArtworkVisibility artworkFor(MediaItem media, {bool backdrop = false}) {
    final field = backdrop ? 'backdrop' : 'poster';
    final shared = _code(media.externalIds['artwork_classification']);
    final specific = _code(media.externalIds['${field}_classification']);
    final label = specific.isEmpty ? shared : specific;
    if (!allowsMedia(media) || _blockedField(shared) || _blockedField(label)) {
      return ArtworkVisibility.placeholder;
    }
    // A work rating does not attest to the safety of its jacket or banner.
    // A separate rating must identify the actual URL on a coarse adult record.
    final artUrl = backdrop ? media.backdropUrl : media.posterUrl;
    final classifiedUrl = media.externalIds['${field}_classified_url'];
    if (_neutralRecord(media) &&
        (artUrl.isEmpty ||
            classifiedUrl != artUrl ||
            !(_nonExplicitField(specific) || specific == 'sensitive'))) {
      return ArtworkVisibility.placeholder;
    }
    final sensitive =
        label == 'sensitive' ||
        _code(media.externalIds['mal_nsfw']) == 'gray' ||
        classifyGenres(media.genres) == ContentRating.sexualized;
    if (label == 'sexualized') return ArtworkVisibility.placeholder;
    if (!sensitive) return ArtworkVisibility.normal;
    if (!allowsSensitiveArtwork) return ArtworkVisibility.placeholder;
    return blurSensitiveArtwork
        ? ArtworkVisibility.blurred
        : ArtworkVisibility.normal;
  }

  MediaItem forDisplay(MediaItem media, {bool supportsBlur = false}) {
    final titleLabel = _code(media.externalIds['title_classification']);
    final description = _code(media.externalIds['description_classification']);
    final poster = artworkFor(media);
    final backdrop = artworkFor(media, backdrop: true);
    bool visible(ArtworkVisibility artwork) =>
        artwork == ArtworkVisibility.normal ||
        (supportsBlur && artwork == ArtworkVisibility.blurred);
    if (_neutralRecord(media)) {
      final visibleRecord = allowsMedia(media);
      final title = !visibleRecord || _blockedField(titleLabel)
          ? ''
          : _bibliographicText(media.title);
      final original = !visibleRecord || _blockedField(titleLabel)
          ? ''
          : _bibliographicText(media.originalTitle);
      final aliases =
          visibleRecord &&
              !_blockedField(titleLabel) &&
              distribution.showsExtendedAdultDetails
          ? {
                  for (final alias in media.aliases.take(32))
                    _bibliographicText(alias),
                }
                .where(
                  (alias) =>
                      alias.isNotEmpty && alias != title && alias != original,
                )
                .take(8)
                .toList(growable: false)
          : const <String>[];
      final reviewedSynopsis = visibleRecord && !_blockedField(description)
          ? _reviewedAdultFields(media)?.synopsis
          : null;
      final overview =
          reviewedSynopsis ??
          (visibleRecord &&
                  _nonExplicitField(description) &&
                  media.externalIds['classified_description_sha256'] ==
                      sha256.convert(utf8.encode(media.overview)).toString()
              ? _bibliographicText(media.overview, maxLength: 4000)
              : '');
      return media.copyWith(
        title: title.isEmpty ? 'Age-restricted title' : title,
        originalTitle: original,
        overview: overview,
        posterUrl: visible(poster) ? null : '',
        backdropUrl: visible(backdrop) ? null : '',
        aliases: aliases,
        seasons: const [],
        genres: visibleRecord
            ? media.genres
                  .where((genre) => _catalogGenres.contains(_code(genre)))
                  .toList()
            : const [],
        clearTrailer: true,
      );
    }
    final sensitiveText =
        _blockedField(description) ||
        classifyGenres(media.genres) == ContentRating.sexualized;
    final sensitiveTitle = _blockedField(titleLabel);
    final keepArt = visible(poster) && visible(backdrop);
    if (keepArt && !sensitiveText && !sensitiveTitle) return media;
    return media.copyWith(
      title: sensitiveTitle ? 'Age-restricted title' : null,
      originalTitle: sensitiveTitle ? '' : null,
      aliases: sensitiveTitle ? const [] : null,
      overview: sensitiveText ? '' : null,
      posterUrl: visible(poster) ? null : '',
      backdropUrl: visible(backdrop) ? null : '',
      seasons:
          poster == ArtworkVisibility.normal &&
              backdrop == ArtworkVisibility.normal
          ? null
          : const [],
      clearTrailer:
          poster != ArtworkVisibility.normal ||
          backdrop != ArtworkVisibility.normal ||
          sensitiveText,
    );
  }

  static bool _nonExplicitField(String label) =>
      label == 'general' || label == 'teen' || label == 'mature';

  static bool _blockedField(String label) => const {
    'adult',
    'explicit',
    'pornographic',
    'prohibited',
    'unknown',
  }.contains(label);

  // Primary title fields are bibliographic text. Suppress clearly explicit
  // labels and text, with no links, embeds or provider markup in this view.
  static String _bibliographicText(String value, {int maxLength = 240}) {
    if (value.isEmpty || value.length > maxLength * 2) return '';
    final text = value.contains('<') || value.contains('&')
        ? html.parseFragment(value).text ?? ''
        : value;
    final plain = text
        .replaceAll(_invisibleCharacters, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (plain.length > maxLength ||
        _explicitWords.hasMatch(plain) ||
        _embeddedLinks.hasMatch(plain)) {
      return '';
    }
    return plain;
  }

  static final _explicitWords = RegExp(
    r'\b(?:porn(?:ography|ographic)?|hentai|xxx|hardcore sex|explicit sex)\b|порнограф|хентай|ポルノ',
    caseSensitive: false,
  );
  static final _embeddedLinks = RegExp(
    r'https?://|!\[[^\]]*\]\(',
    caseSensitive: false,
  );
  static final _invisibleCharacters = RegExp(
    '[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2066-\u2069]',
  );

  static const _catalogGenres = {
    'action',
    'adventure',
    'animation',
    'comedy',
    'crime',
    'documentary',
    'drama',
    'fantasy',
    'history',
    'horror',
    'mystery',
    'psychological',
    'romance',
    'science-fiction',
    'sci-fi',
    'slice-of-life',
    'sports',
    'supernatural',
    'thriller',
    'war',
    'western',
  };

  static ContentRating classifyTmdb(Object? adult, Object? certification) {
    final age = classifyCertification(certification);
    if (age == ContentRating.explicit) return age;
    return switch (adult) {
      true || 'true' => ContentRating.adult,
      false ||
      'false' => age == ContentRating.unknown ? ContentRating.general : age,
      _ => ContentRating.unknown,
    };
  }

  static ContentRating classifyAniList(Object? adult) => switch (adult) {
    true || 'true' => ContentRating.adult,
    false || 'false' => ContentRating.general,
    _ => ContentRating.unknown,
  };

  static ContentRating classifyMal(Object? nsfw, Object? rating) {
    final age = classifyCertification(rating);
    if (age == ContentRating.explicit || _code(nsfw) == 'black') {
      return ContentRating.explicit;
    }
    return switch (_code(nsfw)) {
      'white' => age == ContentRating.unknown ? ContentRating.general : age,
      // MAL uses gray for suggestive material. Only a recognized
      // classification can distinguish this from an ambiguous adult result.
      'gray' when age != ContentRating.unknown => ContentRating.mature,
      'gray' => ContentRating.adult,
      _ => ContentRating.unknown,
    };
  }

  static ContentRating classifyShikimori(Object? rating) =>
      classifyCertification(rating);

  /// A sparse or less restrictive response cannot erase a saved restriction
  /// for the same canonical title.
  static Map<String, String> mergeClassifications(
    Map<String, String> existing,
    Map<String, String> incoming,
  ) {
    final merged = Map<String, String>.of(incoming);
    void preserve(
      List<String> keys,
      ContentRating Function(Map<String, String>) classify,
    ) {
      if (classify(existing).index <= classify(merged).index) return;
      for (final key in keys) {
        final old = existing[key];
        if (old == null) {
          merged.remove(key);
        } else {
          merged[key] = old;
        }
      }
    }

    preserve([
      'tmdb_adult',
      'tmdb_certification',
    ], (ids) => classifyTmdb(ids['tmdb_adult'], ids['tmdb_certification']));
    preserve([
      'anilist_is_adult',
    ], (ids) => classifyAniList(ids['anilist_is_adult']));
    preserve([
      'mal_nsfw',
      'mal_rating',
    ], (ids) => classifyMal(ids['mal_nsfw'], ids['mal_rating']));
    preserve([
      'shikimori_rating',
    ], (ids) => classifyShikimori(ids['shikimori_rating']));
    for (final field in [
      'title',
      'description',
      'artwork',
      'poster',
      'backdrop',
    ]) {
      final key = '${field}_classification';
      if (const {
        'explicit',
        'pornographic',
        'prohibited',
      }.contains(_code(existing[key]))) {
        merged[key] = existing[key]!;
      }
    }
    return merged;
  }

  static ContentRating classifyCertification(Object? rating) =>
      switch (_code(rating)) {
        'g' ||
        'pg' ||
        'tv-y' ||
        'tv-y7' ||
        'tv-g' ||
        'tv-pg' => ContentRating.general,
        'pg-13' ||
        'tv-14' ||
        '12' ||
        '12a' ||
        '13' ||
        '15' ||
        '16' => ContentRating.teen,
        'r' ||
        'r+' ||
        'r-plus' ||
        'r17+' ||
        'tv-ma' ||
        '17' ||
        '18' ||
        'nc-17' ||
        'r18+' => ContentRating.mature,
        'rx' || 'r18' || 'x18+' || 'xxx' => ContentRating.explicit,
        _ => ContentRating.unknown,
      };

  static ContentRating classifyGenres(Iterable<String> genres) {
    final labels = genres.map(_code).toSet();
    if (labels.any(
      const {
        'hentai',
        'pornographic',
        'pornography',
        'sexually-explicit',
        'хентай',
      }.contains,
    )) {
      return ContentRating.explicit;
    }
    return labels.any(const {'ecchi', 'erotica', 'этти', 'эротика'}.contains)
        ? ContentRating.sexualized
        : ContentRating.unknown;
  }

  static String _code(Object? value) => value is String
      ? value.trim().toLowerCase().replaceAll(RegExp(r'[\s_]+'), '-')
      : '';
}
