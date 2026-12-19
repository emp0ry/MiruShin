import '../../../core/content/catalog_text.dart';
import '../../../shared/models/media_item.dart';

enum EntityKind {
  character('Character'),
  staff('Staff'),
  studio('Studio');

  const EntityKind(this.field);
  final String field;
}

typedef EntityKey = ({EntityKind kind, int id});

extension EntityRoute on EntityKey {
  String get encoded => 'anilist:${kind.name}:$id';
}

EntityKey? parseEntityKey(String value) {
  final parts = value.split(':');
  if (parts.length != 3 || parts.first != 'anilist') return null;
  final id = int.tryParse(parts.last);
  if (id == null || id <= 0) return null;
  for (final kind in EntityKind.values) {
    if (kind.name == parts[1]) return (kind: kind, id: id);
  }
  return null;
}

typedef TitleKey = ({int? anilist, int? mal, bool manga});

TitleKey? titleKeyFor(MediaItem item) {
  if (item.id.startsWith('tmdb:') ||
      const {
        'CHARACTER',
        'STAFF',
        'STUDIO',
        'USER',
        'REVIEW',
      }.contains(item.externalIds['anilist_kind']?.toUpperCase()) ||
      parseEntityKey(item.id) != null) {
    return null;
  }
  final manga =
      item.type == MediaType.manga ||
      item.externalIds['anilist_type'] == 'MANGA' ||
      item.id.startsWith('anilist:manga:');
  if (!manga && item.type != MediaType.anime) return null;
  int? positive(String? s) {
    final id = int.tryParse(s ?? '');
    return id != null && id > 0 ? id : null;
  }

  final match = RegExp(
    r'^(anilist|mal):(manga:|anime:)?(\d+)$',
  ).firstMatch(item.id);
  final ani =
      positive(item.externalIds['anilist']) ??
      (match?[1] == 'anilist' ? positive(match?[3]) : null);
  final mal =
      positive(item.externalIds['mal']) ??
      (match?[1] == 'mal' ? positive(match?[3]) : null);
  if (ani == null && mal == null) return null;
  return (anilist: ani, mal: ani == null ? mal : null, manga: manga);
}

class CatalogEntity {
  // Legacy poster collections carry a namespaced entity ID in a MediaItem.
  // Never use the bare provider ID to infer a character, actor or studio.
  static CatalogEntity? fromPoster(MediaItem item) {
    final key = parseEntityKey(item.id);
    if (key == null) return null;
    final uri = Uri.tryParse(item.posterUrl);
    return CatalogEntity(
      key,
      sanitizeCatalogText(item.title),
      image: uri != null && uri.scheme == 'https' && uri.host.isNotEmpty
          ? uri.toString()
          : '',
    );
  }

  const CatalogEntity(
    this.key,
    this.name, {
    this.image = '',
    this.language = '',
  });
  final EntityKey key;
  final String name;
  final String image;
  final String language;
}

class ServiceLink {
  const ServiceLink(
    this.site,
    this.url, {
    this.icon = '',
    this.language = '',
    this.notes = '',
    this.type = 'STREAMING',
  });
  final String site, icon, language, notes, type;
  final Uri url;
}

enum CreditSection {
  relations('Relations'),
  characters('Characters'),
  staff('Staff'),
  recommendations('Recommended titles'),
  anime('Anime'),
  manga('Manga'),
  voices('Voice actors'),
  acting('Voice acting'),
  animeStaff('Anime staff'),
  mangaStaff('Manga staff'),
  works('Works');

  const CreditSection(this.label);
  final String label;
}

typedef Voice = ({CatalogEntity actor, String notes});

class Credit {
  const Credit({
    this.media,
    this.person,
    this.role = '',
    this.voices = const [],
  }) : assert(media != null || person != null);
  final MediaItem? media;
  final CatalogEntity? person;
  final String role;
  final List<Voice> voices;
  String get key => '${media?.id}|${person?.key.encoded}|$role';
}

class CreditPage {
  const CreditPage(this.items, {this.more = false});
  final List<Credit> items;
  final bool more;
}

typedef StudioCredit = ({CatalogEntity studio, bool main});

class TitleConnections {
  const TitleConnections(
    this.id,
    this.sections, {
    this.posterUrl = '',
    this.links = const [],
    this.studios = const [],
  });
  final int id;
  final Map<CreditSection, CreditPage> sections;
  final String posterUrl;
  final List<ServiceLink> links;
  final List<StudioCredit> studios;
}

class EntityProfile {
  const EntityProfile(
    this.entity,
    this.sections, {
    this.description = '',
    this.facts = const [],
    this.favourite,
    this.count = 0,
  });
  final CatalogEntity entity;
  final Map<CreditSection, CreditPage> sections;
  final String description;
  final List<String> facts;
  final bool? favourite;
  final int count;
}
