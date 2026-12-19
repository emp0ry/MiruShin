part of 'anilist_api_client.dart';

typedef _Json = Map<String, dynamic>;

Iterable<_Json> _objects(Object? values) =>
    values is List ? values.whereType<_Json>() : const [];
String _text(Object? value) => value is String ? value.trim() : '';

CatalogEntity? _entity(Object? value, EntityKind kind) {
  if (value is! _Json || value['id'] is! int || (value['id'] as int) <= 0) {
    return null;
  }
  final name = value['name'];
  final label = name is Map
      ? [
          name['userPreferred'],
          name['full'],
          name['native'],
        ].map(_text).where((s) => s.isNotEmpty).firstOrNull
      : _text(name);
  if (label == null || label.isEmpty) return null;
  return CatalogEntity(
    (kind: kind, id: value['id'] as int),
    sanitizeCatalogText(label),
    image: _https((value['image'] as Map?)?['large'])?.toString() ?? '',
    language: _text(value['languageV2']),
  );
}

Uri? _https(Object? raw) {
  final uri = Uri.tryParse(_text(raw));
  return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}

List<ServiceLink> _serviceLinks(_Json media) {
  final seen = <Uri>{};
  final links = <ServiceLink>[];
  for (final link in _objects(media['externalLinks'])) {
    final site = _text(link['site']);
    final uri = _https(link['url']);
    if (site.isEmpty || uri == null || !seen.add(uri)) continue;
    links.add(
      ServiceLink(
        site,
        uri,
        type: _text(link['type']),
        icon: _https(link['icon'])?.toString() ?? '',
        language: _text(link['language']),
        notes: _text(link['notes']),
      ),
    );
  }
  // A provider without a series URL can still supply an episode URL.
  final sites = links.map((link) => link.site.toLowerCase()).toSet();
  for (final episode in _objects(media['streamingEpisodes'])) {
    final site = _text(episode['site']);
    final uri = _https(episode['url']);
    if (site.isNotEmpty &&
        uri != null &&
        !seen.contains(uri) &&
        sites.add(site.toLowerCase())) {
      links.add(ServiceLink(site, uri));
      seen.add(uri);
    }
  }
  return [
    ...links.where((l) => l.type == 'STREAMING'),
    ...links.where((l) => l.type != 'STREAMING'),
  ];
}

const _portrait = 'id name { userPreferred full native } image { large }';
const _voices =
    'voiceActorRoles { roleNotes voiceActor { $_portrait languageV2 } }';
const _poster = '${AniListApiClient._posterFields} format';
const _info = 'pageInfo { hasNextPage }';

// CreditsOverview renders these sections in order after Watch order.
const _titleSections = [
  CreditSection.recommendations,
  CreditSection.relations,
  CreditSection.characters,
  CreditSection.staff,
];

List<CreditSection> _profileSections(EntityKind kind) => switch (kind) {
  EntityKind.character => [
    CreditSection.anime,
    CreditSection.manga,
    CreditSection.voices,
  ],
  EntityKind.staff => [
    CreditSection.acting,
    CreditSection.animeStaff,
    CreditSection.mangaStaff,
  ],
  EntityKind.studio => [CreditSection.works],
};

// Keep page sizes identical between the preview and View all.
String _selection(CreditSection section, {bool manga = false}) {
  const page = r'page:$page,perPage:6';
  const popular = '$page,sort:[POPULARITY_DESC,ID]';
  final type =
      section == CreditSection.mangaStaff || section == CreditSection.manga
      ? 'MANGA'
      : 'ANIME';
  return switch (section) {
    CreditSection.relations =>
      'relations { edges { relationType(version:2) node { $_poster } } }',
    CreditSection.characters =>
      'characters($page,sort:[ROLE,RELEVANCE,ID]) { $_info edges { role node { $_portrait } ${manga ? '' : _voices} } }',
    CreditSection.staff =>
      'staff($page,sort:[RELEVANCE,ID]) { $_info edges { role node { $_portrait } } }',
    CreditSection.recommendations =>
      'recommendations(page:\$page,perPage:12,sort:RATING_DESC) { $_info nodes { mediaRecommendation { $_poster } } }',
    CreditSection.anime || CreditSection.voices =>
      'anime:media(type:ANIME,$popular) { $_info edges { characterRole node { $_poster } $_voices } }',
    CreditSection.manga =>
      'manga:media(type:MANGA,$popular) { $_info edges { characterRole node { $_poster } } }',
    CreditSection.acting =>
      'acting:characterMedia($popular) { $_info edges { characterRole characters { $_portrait } node { $_poster } } }',
    CreditSection.animeStaff || CreditSection.mangaStaff =>
      '${section.name}:staffMedia(type:$type,$popular) { $_info edges { staffRole node { $_poster } } }',
    CreditSection.works =>
      'works:media($popular) { $_info edges { isMainStudio node { $_poster } } }',
  };
}

String _role(Object? value) {
  final raw = _text(value);
  if (raw.isEmpty) return '';
  return raw[0] + raw.substring(1).toLowerCase().replaceAll('_', ' ');
}

List<Voice> _voiceList(_Json edge) => [
  for (final voice in _objects(edge['voiceActorRoles']))
    if (_entity(voice['voiceActor'], EntityKind.staff) case final actor?)
      (actor: actor, notes: _text(voice['roleNotes'])),
];

extension AniListConnections on AniListApiClient {
  CreditPage _readSection(_Json root, CreditSection section) {
    final connection =
        root[section == CreditSection.voices ? 'anime' : section.name];
    if (connection is! _Json) return const CreditPage([]);
    final entries = <String, Credit>{};
    void add(Credit item) => entries.putIfAbsent(item.key, () => item);
    for (final edge in _objects(connection['edges'] ?? connection['nodes'])) {
      final node = edge['node'] ?? edge['mediaRecommendation'];
      if (node is! _Json || AniListApiClient._int(node['id']) <= 0) continue;
      if (section == CreditSection.characters ||
          section == CreditSection.staff) {
        final character = section == CreditSection.characters;
        final person = _entity(
          node,
          character ? EntityKind.character : EntityKind.staff,
        );
        if (person != null) {
          add(
            Credit(
              person: person,
              role: character ? _role(edge['role']) : _text(edge['role']),
              voices: _voiceList(edge),
            ),
          );
        }
        continue;
      }
      if (!showAdultContent && node['isAdult'] == true) continue;
      final media = _mediaFromJson(node);
      if (!policy.allowsRecommendation(media)) continue;
      if (section == CreditSection.acting) {
        for (final person in _objects(edge['characters'])) {
          final character = _entity(person, EntityKind.character);
          if (character != null) {
            add(
              Credit(
                media: media,
                person: character,
                role: _role(edge['characterRole']),
              ),
            );
          }
        }
      } else if (section == CreditSection.voices) {
        for (final voice in _voiceList(edge)) {
          add(
            Credit(
              media: media,
              person: voice.actor,
              role: [
                voice.actor.language,
                voice.notes,
              ].where((s) => s.isNotEmpty).join(' · '),
            ),
          );
        }
      } else {
        final role = switch (section) {
          CreditSection.relations => _role(edge['relationType']),
          CreditSection.works =>
            edge['isMainStudio'] == true ? 'Animation studio' : 'Producer',
          CreditSection.animeStaff ||
          CreditSection.mangaStaff => _text(edge['staffRole']),
          _ => _role(edge['characterRole']),
        };
        add(Credit(media: media, role: role));
      }
    }
    return CreditPage(
      entries.values.toList(),
      more: _pageHasNext(connection['pageInfo']),
    );
  }

  Future<TitleConnections?> titleConnections(TitleKey key) async {
    final lookup = key.anilist != null ? 'id' : 'idMal';
    final type = key.manga ? 'MANGA' : 'ANIME';
    final selection = _titleSections
        .map((s) => _selection(s, manga: key.manga))
        .join('\n');
    final data = await _post(
      '''
      query TitleConnections(\$id:Int!,\$page:Int!) {
        Media($lookup:\$id,type:$type$_isAdultClause) {
          id idMal type isAdult genres coverImage { large }
          externalLinks { site url type icon language notes }
          streamingEpisodes { site url }
          studios { edges { isMain node { id name } } }
          $selection
        }
      }
    ''',
      {'id': key.anilist ?? key.mal, 'page': 1},
    );
    final root = data['Media'];
    if (root is! _Json ||
        root['type'] != type ||
        root[lookup] != (key.anilist ?? key.mal) ||
        root['id'] is! int ||
        !policy.allowsRecommendation(_mediaFromJson(root))) {
      return null;
    }
    final studios = <StudioCredit>[];
    final seen = <(int, bool)>{};
    for (final edge in _objects((root['studios'] as Map?)?['edges'])) {
      final studio = _entity(edge['node'], EntityKind.studio);
      final main = edge['isMain'] == true;
      if (studio != null && seen.add((studio.key.id, main))) {
        studios.add((studio: studio, main: main));
      }
    }
    return TitleConnections(
      root['id'] as int,
      {
        for (final section in _titleSections)
          section: _readSection(root, section),
      },
      posterUrl:
          _https((root['coverImage'] as Map?)?['large'])?.toString() ?? '',
      links: _serviceLinks(root),
      studios: studios,
    );
  }

  Future<EntityProfile> entityProfile(EntityKey key) async {
    final kind = key.kind;
    final fields = switch (kind) {
      EntityKind.character =>
        '$_portrait description(asHtml:false) age gender bloodType',
      EntityKind.staff =>
        '$_portrait description(asHtml:false) languageV2 primaryOccupations homeTown age',
      EntityKind.studio => 'id name isAnimationStudio',
    };
    final sections = _profileSections(kind);
    final selections = sections
        .where((s) => s != CreditSection.voices)
        .map((s) => _selection(s))
        .join('\n');
    final data = await _post(
      '''
      query CatalogProfile(\$id:Int!,\$page:Int!) {
        ${kind.field}(id:\$id){ $fields favourites isFavourite $selections }
      }
    ''',
      {'id': key.id, 'page': 1},
      authenticated: hasAccessToken,
    );
    final raw = data[kind.field];
    final entity = _entity(raw, kind);
    if (raw is! _Json || entity == null || entity.key != key) {
      throw const FormatException('Missing profile');
    }
    final age = raw['age']?.toString() ?? '';
    final facts = [
      if (raw['isAnimationStudio'] is bool)
        raw['isAnimationStudio'] == true ? 'Animation studio' : 'Producer',
      if (_text((raw['name'] is Map) ? raw['name']['native'] : null)
          case final name when name.isNotEmpty && name != entity.name)
        name,
      if (raw['primaryOccupations'] case final List jobs)
        ...jobs.whereType<String>(),
      if (entity.language.isNotEmpty) entity.language,
      if (_text(raw['gender']).isNotEmpty) _text(raw['gender']),
      if (age.isNotEmpty) 'Age · $age',
      if (_text(raw['homeTown']).isNotEmpty) _text(raw['homeTown']),
      if (_text(raw['bloodType']).isNotEmpty)
        'Blood type · ${raw['bloodType']}',
    ];
    return EntityProfile(
      entity,
      {for (final section in sections) section: _readSection(raw, section)},
      facts: facts,
      description: _text(raw['description']),
      count: AniListApiClient._int(raw['favourites']),
      favourite: hasAccessToken ? raw['isFavourite'] as bool? : null,
    );
  }

  Future<CreditPage> creditPage({
    required int id,
    required CreditSection section,
    required int page,
    EntityKind? kind,
    bool manga = false,
  }) async {
    final field = kind?.field ?? 'Media';
    final filter = kind == null
        ? ',type:${manga ? 'MANGA' : 'ANIME'}$_isAdultClause'
        : '';
    final data = await _post(
      '''
      query CreditPage(\$id:Int!,\$page:Int!) {
        $field(id:\$id$filter){ id ${_selection(section, manga: manga)} }
      }
    ''',
      {'id': id, 'page': page},
    );
    final root = data[field];
    if (root is! _Json || root['id'] != id) {
      throw const FormatException('Missing connection');
    }
    return _readSection(root, section);
  }

  Future<bool> entityFavourite(EntityKey key) async {
    final data = await _post(
      'query EntityFavourite(\$id:Int!){ ${key.kind.field}(id:\$id){ isFavourite } }',
      {'id': key.id},
      authenticated: true,
    );
    final value = (data[key.kind.field] as Map?)?['isFavourite'];
    if (value is! bool) throw const FormatException('Missing favourite state');
    return value;
  }

  Future<void> toggleEntityFavourite(EntityKey key) async {
    final result = await _post(
      'mutation ToggleEntityFavourite(\$id:Int!){ ToggleFavourite(${key.kind.name}Id:\$id){ __typename } }',
      {'id': key.id},
      authenticated: true,
    );
    if (result['ToggleFavourite'] == null) {
      throw const FormatException('Missing favourite result');
    }
  }
}
