import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../shared/models/media_item.dart';
import 'catalog_text.dart';
import 'distribution_profile.dart';

enum ContentRating {
  unknown,
  general,
  teen,
  mature,
  sexualized,
  adult,
  nsfw,
  explicit,
  prohibited,
}

enum ArtworkVisibility { normal, blurred, placeholder }

/// Reasons are intentionally free of title, source and user identifiers.
enum ContentReason {
  available,
  distribution,
  age,
  matureDisabled,
  metadataDisabled,
  providerPreference,
  unclassified,
  providerRestricted,
  explicit,
  prohibited,
  metadataOnly,
  recommendation,
}

typedef CatalogDecision = ({
  String? provider,
  ContentRating rating,
  ContentReason reason,
});

extension CatalogAccess on CatalogDecision {
  bool get visible => reason == ContentReason.available;
  bool get designated =>
      rating == ContentRating.adult || rating == ContentRating.nsfw;
  bool get requiresFieldChecks => designated || rating == ContentRating.unknown;
}

class ContentSafetyPolicy {
  const ContentSafetyPolicy({
    this.storeEdition = false,
    this.distribution = DistributionProfile.current,
    this.knownMinor = false,
    this.adultEligible = false,
    this.deviceAdultConfirmed = false,
    this.guestDeclared = false,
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
  final bool guestDeclared;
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
    guestDeclared,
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

  bool get hasAgeSignal =>
      allowsNeutralAdultMetadata &&
      (adultEligible ||
          deviceAdultConfirmed ||
          (guestDeclared && distribution.allowsGuestDeclaration));
  bool get adultMetadataEnabled =>
      hasAgeSignal &&
      (adultEligible && tmdbAdultOptIn ||
          (deviceAdultConfirmed ||
                  guestDeclared && distribution.allowsGuestDeclaration) &&
              deviceAdultOptIn);

  // A catalog opt-in never installs an addon or grants access to its origin.
  bool get allowsAdultCatalog =>
      distribution.allowsAdultDesignatedCatalog && adultMetadataEnabled;

  bool get allowsAniListAdultPreference =>
      allowsNeutralAdultMetadata && (adultEligible || deviceAdultConfirmed);
  bool get allowsTmdbAdult => adultMetadataEnabled;
  bool get allowsAniListAdult => hasAgeSignal && aniListAdultOptIn;
  bool get allowsMalGrayMetadata => adultMetadataEnabled;
  bool get allowsSensitiveArtwork =>
      allowsNeutralAdultMetadata &&
      (adultEligible || deviceAdultConfirmed || allowsAdultCatalog);

  bool allowsAddonClaim(ContentRating rating) => switch (rating) {
    ContentRating.general ||
    ContentRating.teen => distribution != DistributionProfile.invalid,
    ContentRating.mature => allowsMature,
    ContentRating.adult || ContentRating.sexualized => allowsAdultCatalog,
    _ => false,
  };

  static const _providers = ['tmdb', 'anilist', 'mal', 'shikimori'];

  static ContentRating _providerRating(
    Map<String, String> ids,
    String provider,
  ) => switch (provider) {
    'tmdb' => classifyTmdb(
      ids['tmdb_adult'],
      ids['tmdb_certification'],
      region: ids['tmdb_certification_region'],
    ),
    'anilist' => classifyAniList(ids['anilist_is_adult']),
    'mal' => classifyMal(ids['mal_nsfw'], ids['mal_rating']),
    'shikimori' => classifyShikimori(ids['shikimori_rating']),
    _ => ContentRating.unknown,
  };

  // Public presence must honor 18+ labels even from secondary catalogs and
  // saved downloads, regardless of the viewer's local content preferences.
  static bool allowsPublicPresence(
    Map<String, String> ids, {
    Iterable<ContentRating> sourceRatings = const [],
  }) {
    if (sourceRatings.any(
      (rating) => rating.index > ContentRating.mature.index,
    )) {
      return false;
    }
    if (ids.isEmpty) return true;
    for (final provider in _providers) {
      if (_providerRating(ids, provider).index > ContentRating.mature.index) {
        return false;
      }
    }
    // The catalog groups some 18+ certifications with ordinary R/17+ titles.
    for (final key in const [
      'tmdb_certification',
      'mal_rating',
      'shikimori_rating',
    ]) {
      if (const {
        '18',
        '18+',
        'r18',
        'r18+',
        'nc-17',
      }.contains(_code(ids[key]))) {
        return false;
      }
    }
    for (final key in const [
      'title_classification',
      'artwork_classification',
      'poster_classification',
    ]) {
      final label = _code(ids[key]);
      if (_blockedField(label) ||
          const {'nsfw', 'sexualized', 'sensitive'}.contains(label)) {
        return false;
      }
    }
    final saved = ids['addon_source_ratings'];
    return saved == null ||
        saved.split(',').every((label) => _nonExplicitField(_code(label)));
  }

  // The raw provider fields are retained in externalIds through cache and
  // library round trips. Classify only the canonical provider when known.
  // Legacy records without an exact owner must respect every supplied veto.
  static ({String? provider, ContentRating rating}) classify(MediaItem media) {
    final ids = media.externalIds;
    final primary = _catalogSource(media);
    if (primary != null) {
      final rating = _providerRating(ids, primary);
      return (provider: primary, rating: rating);
    }
    String? source;
    var strongest = ContentRating.unknown;
    for (final key in _providers) {
      final rating = _providerRating(ids, key);
      if (rating == ContentRating.adult && strongest == ContentRating.adult) {
        // No canonical owner to break a tie between provider-specific gates.
        source = null;
      } else if (rating.index > strongest.index) {
        source = key;
        strongest = rating;
      }
    }
    if (strongest == ContentRating.unknown &&
        media.sourceProvider == 'Local file') {
      source = 'local';
      strongest = ContentRating.general;
    }
    return (provider: source, rating: strongest);
  }

  CatalogDecision decisionFor(MediaItem media) {
    final evidence = classify(media);
    final provider = evidence.provider;
    final rating = evidence.rating;
    final reason = switch (rating) {
      ContentRating.prohibited => ContentReason.prohibited,
      ContentRating.explicit => ContentReason.explicit,
      _ when distribution == DistributionProfile.invalid =>
        ContentReason.distribution,
      ContentRating.unknown => ContentReason.unclassified,
      ContentRating.general || ContentRating.teen => ContentReason.available,
      _ when knownMinor => ContentReason.age,
      _ when storeEdition => ContentReason.distribution,
      ContentRating.mature =>
        allowsMature ? ContentReason.available : ContentReason.matureDisabled,
      ContentRating.sexualized =>
        allowsAdultCatalog
            ? ContentReason.available
            : ContentReason.providerRestricted,
      ContentRating.nsfw =>
        allowsAdultCatalog && _catalogSource(media) == 'mal'
            ? ContentReason.available
            : ContentReason.providerRestricted,
      ContentRating.adult when !hasAgeSignal => ContentReason.age,
      ContentRating.adult when !adultMetadataEnabled && !allowsAniListAdult =>
        ContentReason.metadataDisabled,
      ContentRating.adult when provider == 'anilist' =>
        allowsAniListAdult
            ? ContentReason.available
            : ContentReason.providerPreference,
      ContentRating.adult when provider == 'mal' || provider == 'tmdb' =>
        adultMetadataEnabled
            ? ContentReason.available
            : ContentReason.metadataDisabled,
      _ => ContentReason.providerRestricted,
    };
    return (provider: provider, rating: rating, reason: reason);
  }

  bool allowsMedia(MediaItem media) => decisionFor(media).visible;

  bool isProviderDesignated(MediaItem media) => decisionFor(media).designated;

  bool requiresSelectedSource(MediaItem media) =>
      isProviderDesignated(media) && !distribution.allowsAdultDesignatedCatalog;

  ContentReason sourceDecision(MediaItem media, {bool selected = false}) {
    final decision = decisionFor(media);
    if (!decision.visible) return decision.reason;
    if (!decision.requiresFieldChecks ||
        distribution.allowsAdultDesignatedCatalog) {
      return ContentReason.available;
    }
    return selected && !guestDeclared && distribution.allowsSelectedAddonSources
        ? ContentReason.available
        : ContentReason.metadataOnly;
  }

  bool allowsSources(MediaItem media) =>
      sourceDecision(media) == ContentReason.available;

  bool allowsSelectedAddonSources(MediaItem media) =>
      isProviderDesignated(media) && allowsInstalledAddonSources(media);

  bool allowsInstalledAddonSources(MediaItem media) =>
      sourceDecision(media, selected: true) == ContentReason.available;

  bool allowsClassifiedUserVideo(MediaItem media) =>
      media.type != MediaType.manga && allowsSelectedAddonSources(media);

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
    if (classify(media).rating != ContentRating.unknown) {
      return allowsInstalledAddonSources(media);
    }
    // Preserve existing local playback and durable history even when a
    // sparse inventory record has no provider classification.
    return labels != null || allowsMature;
  }

  bool requiresLivePlaybackPolicy(MediaItem media) =>
      classify(media).rating.index >= ContentRating.mature.index;

  /// Fetch an alternate catalog only for a visible, age-eligible details page
  /// with no usable primary cover. The identity must come from a catalog link.
  ({String provider, int id})? alternateCatalogCover(MediaItem media) {
    if (!distribution.showsExtendedAdultDetails ||
        !allowsSensitiveArtwork ||
        !isProviderDesignated(media) ||
        !allowsMedia(media) ||
        (!_canUseAlternateArtwork(media, backdrop: false) &&
            !_canUseAlternateArtwork(media, backdrop: true))) {
      return null;
    }
    final provider = switch (_catalogSource(media)) {
      'anilist' => 'mal',
      'mal' when int.tryParse(media.externalIds['anilist'] ?? '') != null =>
        'anilist',
      'mal' => 'anilist_by_mal',
      _ => null,
    };
    if (provider == null) return null;
    final key = provider == 'anilist_by_mal' ? 'mal' : provider;
    final id = int.tryParse(media.externalIds[key] ?? '');
    return id != null && id > 0 ? (provider: provider, id: id) : null;
  }

  bool _canUseAlternateArtwork(MediaItem media, {required bool backdrop}) {
    final field = backdrop ? 'backdrop' : 'poster';
    return artworkFor(media, backdrop: backdrop) ==
            ArtworkVisibility.placeholder &&
        !_blockedField(_code(media.externalIds['artwork_classification'])) &&
        !_blockedField(_code(media.externalIds['${field}_classification']));
  }

  /// Use the linked catalog's own primary images. Its rating cannot approve
  /// an image from the original record or an unrelated third-party URL.
  MediaItem withAlternateCatalogCover(MediaItem media, MediaItem alternate) {
    final target = alternateCatalogCover(media);
    final source = _catalogSource(alternate);
    if (target == null || media.type != alternate.type) return media;
    final targetProvider = target.provider == 'anilist_by_mal'
        ? 'anilist'
        : target.provider;
    final identityKey = target.provider == 'anilist_by_mal'
        ? 'mal'
        : target.provider;
    if (alternate.externalIds[identityKey] != target.id.toString() ||
        (targetProvider == 'anilist' &&
            alternate.externalIds['mal'] != media.externalIds['mal'])) {
      return media;
    }
    if (source == 'shikimori') {
      final rating = classifyShikimori(
        alternate.externalIds['shikimori_rating'],
      );
      if (targetProvider != 'mal' ||
          alternate.externalIds['shikimori_is_censored'] != 'false' ||
          !allowsClassifiedVideoRating(rating)) {
        return media;
      }
    } else if (source != targetProvider ||
        !allowsMedia(alternate) ||
        isProviderDesignated(alternate) ||
        (source == 'mal' &&
            _code(alternate.externalIds['mal_nsfw']) != 'white')) {
      return media;
    }
    final ids = Map<String, String>.of(media.externalIds);
    String? alternateUrl(bool backdrop) {
      final field = backdrop ? 'backdrop' : 'poster';
      if (!_canUseAlternateArtwork(media, backdrop: backdrop) ||
          artworkFor(alternate, backdrop: backdrop) !=
              ArtworkVisibility.normal) {
        return null;
      }
      final value = backdrop ? alternate.backdropUrl : alternate.posterUrl;
      final url = Uri.tryParse(value);
      if (url == null ||
          url.scheme != 'https' ||
          url.userInfo.isNotEmpty ||
          url.hasPort) {
        return null;
      }
      final kind = media.type == MediaType.manga ? 'manga' : 'anime';
      final imageType = backdrop ? 'banner' : 'cover';
      final owned = switch (source) {
        'mal' =>
          !backdrop &&
              url.host == 'cdn.myanimelist.net' &&
              url.path.startsWith('/images/$kind/'),
        'anilist' =>
          url.host == 's4.anilist.co' &&
              url.path.startsWith('/file/anilistcdn/media/$kind/$imageType/'),
        'shikimori' =>
          !backdrop &&
              url.host == 'shikimori.io' &&
              url.path.startsWith('/uploads/poster/animes/'),
        _ => false,
      };
      if (!owned) return null;
      ids['${field}_classification'] = 'sensitive';
      ids['${field}_classified_url'] = value;
      return value;
    }

    final poster = alternateUrl(false);
    final backdrop = alternateUrl(true);
    if (poster == null && backdrop == null) return media;
    return media.copyWith(
      posterUrl: poster,
      backdropUrl: backdrop,
      externalIds: ids,
    );
  }

  static String? _catalogSource(MediaItem media) {
    final ids = media.externalIds;
    final manga = media.type == MediaType.manga;
    bool exact(String provider, String route) {
      final providerId = int.tryParse(ids[provider] ?? '');
      return providerId != null &&
          providerId > 0 &&
          media.id == '$route:$providerId';
    }

    return switch (media.sourceProvider) {
      'AniList'
          when media.type == MediaType.anime && exact('anilist', 'anilist') =>
        'anilist',
      'AniList Manga' when manga && exact('anilist', 'anilist:manga') =>
        'anilist',
      'MyAnimeList'
          when (manga || media.type == MediaType.anime) &&
              exact('mal', manga ? 'mal:manga' : 'mal') =>
        'mal',
      'Shikimori'
          when media.type == MediaType.anime &&
              exact('shikimori', 'shikimori') =>
        'shikimori',
      'TMDB'
          when media.type == MediaType.movie && exact('tmdb', 'tmdb:movie') =>
        'tmdb',
      'TMDB' when media.type == MediaType.series && exact('tmdb', 'tmdb:tv') =>
        'tmdb',
      'TMDB'
          when media.type == MediaType.anime &&
              (exact('tmdb', 'tmdb:anime') || exact('tmdb', 'tmdb:tv')) =>
        'tmdb',
      _ => null,
    };
  }

  ContentReason recommendationDecision(MediaItem media) {
    final decision = decisionFor(media);
    if (!decision.visible) return decision.reason;
    return decision.requiresFieldChecks
        ? ContentReason.recommendation
        : ContentReason.available;
  }

  bool allowsRecommendation(MediaItem media) =>
      recommendationDecision(media) == ContentReason.available;

  // Bind the original image to its field. Enrichment or a stale cache entry
  // cannot silently transfer this evidence to a replacement image.
  static Map<String, String> providerArtwork(String poster, String backdrop) {
    final fields = <String, String>{};
    for (final entry in {'poster': poster, 'backdrop': backdrop}.entries) {
      final uri = Uri.tryParse(entry.value);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.hasPort ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment) {
        continue;
      }
      fields['${entry.key}_provider_sha256'] = sha256
          .convert(utf8.encode(entry.value))
          .toString();
    }
    return fields;
  }

  ArtworkVisibility artworkFor(MediaItem media, {bool backdrop = false}) =>
      _artwork(media, decisionFor(media), backdrop: backdrop);

  ArtworkVisibility _artwork(
    MediaItem media,
    CatalogDecision decision, {
    bool backdrop = false,
  }) {
    final field = backdrop ? 'backdrop' : 'poster';
    final shared = _code(media.externalIds['artwork_classification']);
    final specific = _code(media.externalIds['${field}_classification']);
    final label = specific.isEmpty ? shared : specific;
    if (!decision.visible || _blockedField(shared) || _blockedField(label)) {
      return ArtworkVisibility.placeholder;
    }
    // A work rating does not attest to the safety of its jacket or banner.
    // Field evidence must identify the actual URL on a coarse adult record.
    final artUrl = backdrop ? media.backdropUrl : media.posterUrl;
    final classifiedUrl = media.externalIds['${field}_classified_url'];
    final originalSensitive =
        decision.rating == ContentRating.adult &&
        distribution.allowsAdultDesignatedCatalog &&
        _catalogSource(media) != null &&
        label.isEmpty &&
        classifiedUrl == null &&
        artUrl.isNotEmpty &&
        media.externalIds['${field}_provider_sha256'] ==
            sha256.convert(utf8.encode(artUrl)).toString();
    if (decision.requiresFieldChecks &&
        !originalSensitive &&
        (artUrl.isEmpty ||
            classifiedUrl != artUrl ||
            !(_nonExplicitField(specific) || specific == 'sensitive'))) {
      return ArtworkVisibility.placeholder;
    }
    final sensitive =
        originalSensitive ||
        label == 'sensitive' ||
        (_catalogSource(media) == 'mal' &&
            _code(media.externalIds['mal_nsfw']) == 'gray');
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
    final decision = decisionFor(media);
    final poster = _artwork(media, decision);
    final backdrop = _artwork(media, decision, backdrop: true);
    bool visible(ArtworkVisibility artwork) =>
        artwork == ArtworkVisibility.normal ||
        (supportsBlur && artwork == ArtworkVisibility.blurred);
    if (decision.designated ||
        (!decision.visible && decision.rating != ContentRating.unknown)) {
      final visibleRecord = decision.visible;
      final title = !visibleRecord || _blockedField(titleLabel)
          ? ''
          : sanitizeCatalogText(media.title);
      final original = !visibleRecord || _blockedField(titleLabel)
          ? ''
          : sanitizeCatalogText(media.originalTitle);
      final aliases =
          visibleRecord &&
              !_blockedField(titleLabel) &&
              distribution.showsExtendedAdultDetails
          ? {for (final alias in media.aliases) sanitizeCatalogText(alias)}
                .where(
                  (alias) =>
                      alias.isNotEmpty && alias != title && alias != original,
                )
                .toList(growable: false)
          : const <String>[];
      final boundDescription =
          _nonExplicitField(description) &&
          media.externalIds['classified_description_sha256'] ==
              sha256.convert(utf8.encode(media.overview)).toString();
      final catalogSynopsis =
          (description.isEmpty || _nonExplicitField(description)) &&
          distribution.showsExtendedAdultDetails &&
          _catalogSource(media) != null;
      final overview =
          visibleRecord &&
              !_blockedField(description) &&
              (boundDescription || catalogSynopsis)
          ? sanitizeCatalogText(media.overview, maxLength: 4000)
          : '';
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
                  .map(sanitizeCatalogText)
                  .where((v) => v.isNotEmpty)
                  .toList()
            : const [],
        clearTrailer: true,
      );
    }
    final sensitiveText = _blockedField(description);
    final sensitiveTitle = _blockedField(titleLabel);
    final title = sanitizeCatalogText(media.title);
    final original = sanitizeCatalogText(media.originalTitle);
    final overview = sanitizeCatalogText(media.overview, maxLength: 12000);
    final aliases = media.aliases
        .map(sanitizeCatalogText)
        .toList(growable: false);
    if (visible(poster) &&
        visible(backdrop) &&
        !sensitiveText &&
        !sensitiveTitle &&
        title == media.title &&
        original == media.originalTitle &&
        overview == media.overview &&
        _sameAliases(aliases, media.aliases)) {
      return media;
    }
    return media.copyWith(
      title: sensitiveTitle ? 'Age-restricted title' : title,
      originalTitle: sensitiveTitle ? '' : original,
      aliases: sensitiveTitle ? const [] : aliases,
      overview: sensitiveText ? '' : overview,
      posterUrl: visible(poster) ? null : '',
      backdropUrl: visible(backdrop) ? null : '',
      seasons:
          poster == ArtworkVisibility.normal &&
              backdrop == ArtworkVisibility.normal
          ? null
          : const [],
      clearTrailer:
          poster != ArtworkVisibility.normal ||
          backdrop != ArtworkVisibility.normal,
    );
  }

  static bool _sameAliases(List<String> first, List<String> second) {
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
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

  static ContentRating classifyTmdb(
    Object? adult,
    Object? certification, {
    String? region,
  }) {
    final age = classifyTmdbCertification(certification, region: region);
    if (age == ContentRating.explicit) return age;
    return switch (adult) {
      true || 'true' => ContentRating.adult,
      false ||
      'false' => age == ContentRating.unknown ? ContentRating.general : age,
      _ => age,
    };
  }

  static ContentRating classifyTmdbCertification(
    Object? certification, {
    String? region,
  }) {
    // BBFC R18 is an explicit classification. New Zealand R18 is the
    // minimum age, independent of its content warning.
    if (_code(certification) != 'r18') {
      return classifyCertification(certification);
    }
    return switch (_code(region)) {
      'gb' => ContentRating.explicit,
      'nz' => ContentRating.mature,
      _ => ContentRating.adult,
    };
  }

  static ContentRating classifyAniList(Object? adult) => switch (adult) {
    true || 'true' => ContentRating.adult,
    false || 'false' => ContentRating.general,
    _ => ContentRating.unknown,
  };

  static ContentRating classifyMal(Object? nsfw, Object? rating) {
    final age = classifyCertification(rating);
    if (age == ContentRating.explicit) {
      return ContentRating.explicit;
    }
    return switch (_code(nsfw)) {
      'white' => age == ContentRating.unknown ? ContentRating.general : age,
      // Black is a provider NSFW flag. Rx is checked separately above.
      'black' => ContentRating.nsfw,
      // Gray is uncertain. Use the supplied age rating where available.
      'gray' when age != ContentRating.unknown => ContentRating.mature,
      'gray' => ContentRating.adult,
      _ => age,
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

    preserve(
      ['tmdb_adult', 'tmdb_certification', 'tmdb_certification_region'],
      (ids) => classifyTmdb(
        ids['tmdb_adult'],
        ids['tmdb_certification'],
        region: ids['tmdb_certification_region'],
      ),
    );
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
        'rx' || 'x18+' || 'xxx' => ContentRating.explicit,
        _ => ContentRating.unknown,
      };

  static String _code(Object? value) => value is String
      ? value.trim().toLowerCase().replaceAll(RegExp(r'[\s_]+'), '-')
      : '';
}
