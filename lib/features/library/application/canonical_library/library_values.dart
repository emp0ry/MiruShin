part of '../canonical_library_repository.dart';

Map<String, dynamic> _jsonMap(Object? source) {
  if (source is Map<String, dynamic>) return Map<String, dynamic>.from(source);
  if (source is Map) return Map<String, dynamic>.from(source);
  if (source is! String || source.isEmpty) return <String, dynamic>{};
  try {
    final Object? decoded = jsonDecode(source);
    return decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};
  } on Object {
    return <String, dynamic>{};
  }
}

Object? _decodeJsonValue(String source) {
  try {
    return jsonDecode(source);
  } on Object {
    return source;
  }
}

Set<String> _jsonStringSet(String source) {
  try {
    final Object? decoded = jsonDecode(source);
    return decoded is List
        ? decoded.map((Object? value) => '$value').toSet()
        : <String>{};
  } on Object {
    return <String>{};
  }
}

Set<String> _dynamicStringSet(Object? value) {
  if (value is String) return _jsonStringSet(value);
  return value is List
      ? value.map((Object? item) => '$item').toSet()
      : <String>{};
}

UserMediaField? _fieldFromPersistedName(String value) {
  for (final UserMediaField field in UserMediaField.values) {
    if (field.name == value) return field;
  }
  return null;
}

UserMediaPatch _patchFromState(
  UserMediaState state,
  Set<UserMediaField> fields,
) {
  final ProviderUserMediaState? provider =
      state.providerStates[TrackerSource.anilist];
  final ProviderUserMediaState? mal = state.providerStates[TrackerSource.mal];
  final String malRewatchKey = state.identity.mediaKind == 'manga'
      ? 'rereadValue'
      : 'rewatchValue';
  return UserMediaPatch(
    status: state.status,
    progress: state.progress,
    progressVolumes: state.progressVolumes,
    score: state.score,
    notes: state.notes,
    repeat: state.repeat,
    startedAt: state.startedAt,
    completedAt: state.completedAt,
    priority: (provider?.data['priority'] as num?)?.toInt(),
    private: provider?.data['private'] as bool?,
    hiddenFromStatusLists: provider?.data['hiddenFromStatusLists'] as bool?,
    customLists: _providerBoolMap(provider?.data['customLists']),
    advancedScores: _providerDoubleMap(provider?.data['advancedScores']),
    scoreFormat: provider?.data['scoreFormat']?.toString(),
    malPriority: (mal?.data['priority'] as num?)?.toInt(),
    malRewatchValue: (mal?.data[malRewatchKey] as num?)?.toInt(),
    malTags: _providerStringList(mal?.data['tags']),
    fields: fields,
  );
}

int _revisionEditTime(Object? revision) =>
    _revisionLeaves(revision).fold<int>(0, (latest, leaf) {
      final data = _jsonMap(leaf);
      final value =
          data['origin'] == 'provider' && data['editTimeVerified'] != true
          ? 0
          : (data['occurredAtMs'] as num?)?.toInt() ?? 0;
      return value > latest ? value : latest;
    });

UserMediaPatch _patchSubset(UserMediaPatch patch, Set<UserMediaField> fields) =>
    UserMediaPatch(
      status: patch.status,
      progress: patch.progress,
      progressVolumes: patch.progressVolumes,
      score: patch.score,
      notes: patch.notes,
      repeat: patch.repeat,
      startedAt: patch.startedAt,
      completedAt: patch.completedAt,
      priority: patch.priority,
      private: patch.private,
      hiddenFromStatusLists: patch.hiddenFromStatusLists,
      customLists: patch.customLists,
      advancedScores: patch.advancedScores,
      scoreFormat: patch.scoreFormat,
      malPriority: patch.malPriority,
      malRewatchValue: patch.malRewatchValue,
      malTags: patch.malTags,
      favorite: patch.favorite,
      delete: patch.delete,
      fields: fields,
    );

List<Object?> _revisionLeaves(Object? value) =>
    value is List ? value.expand(_revisionLeaves).toList() : <Object?>[value];

Iterable<String> _revisionOrigins(Object? value) =>
    _revisionLeaves(value).map((v) => '${_jsonMap(v)['origin'] ?? ''}');

Object? _canonicalFieldValue(
  String field,
  UserMediaState? state, {
  required bool membership,
  required bool favorite,
}) {
  if (field == 'membership') return membership;
  if (field == 'favorite') return favorite;
  if (state == null) return null;
  final mediaField = _fieldFromPersistedName(field);
  if (mediaField == null) return null;
  final value = _patchFromState(state, {mediaField}).toJson()[field];
  return switch (mediaField) {
    UserMediaField.score ||
    UserMediaField.priority ||
    UserMediaField.malPriority ||
    UserMediaField.malRewatchValue => value ?? 0,
    UserMediaField.private ||
    UserMediaField.hiddenFromStatusLists => value ?? false,
    UserMediaField.malTags => _providerStringList(value)..sort(),
    UserMediaField.startedAt ||
    UserMediaField.completedAt => providerFieldValue(state, mediaField),
    UserMediaField.customLists || UserMediaField.advancedScores => {
      if (value is Map)
        for (final entry in value.entries)
          if (entry.value != false && entry.value != 0) entry.key: entry.value,
    },
    _ => value,
  };
}

bool _jsonEquivalent(Object? left, Object? right) {
  if (left is Map && right is Map) {
    return left.length == right.length &&
        left.entries.every(
          (entry) =>
              right.containsKey(entry.key) &&
              _jsonEquivalent(entry.value, right[entry.key]),
        );
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (int index = 0; index < left.length; index++) {
      if (!_jsonEquivalent(left[index], right[index])) return false;
    }
    return true;
  }
  return left == right;
}

Map<String, bool> _providerBoolMap(Object? value) {
  if (value is! Map) return <String, bool>{};
  return <String, bool>{
    for (final MapEntry<dynamic, dynamic> entry in value.entries)
      '${entry.key}': entry.value == true,
  };
}

Map<String, double> _providerDoubleMap(Object? value) {
  if (value is! Map) return <String, double>{};
  return <String, double>{
    for (final MapEntry<dynamic, dynamic> entry in value.entries)
      if (entry.value is num) '${entry.key}': (entry.value as num).toDouble(),
  };
}

List<String> _providerStringList(Object? value) {
  if (value is! List) return <String>[];
  return value
      .map((Object? item) => '$item'.trim())
      .where((String item) => item.isNotEmpty)
      .toSet()
      .toList(growable: true);
}
