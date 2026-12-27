/// Empty values mean that the source omitted a label. Only filters use '*'.
typedef ReaderTranslation = ({String language, String team});
typedef ReaderTranslationMenu = ({
  Map<ReaderTranslation, int> options,
  ReaderTranslation? current,
  void Function(ReaderTranslation) select,
});

ReaderTranslation readerTranslation(Object? language, Object? team) {
  String clean(Object? value, int limit) {
    if (value is! String || value.length > limit) return '';
    final label = value.trim();
    return label == '*' ? '' : label;
  }

  final raw = clean(language, 48);
  final code = RegExp(r'^[a-zA-Z]{2,3}([-_][a-zA-Z]{2})?$').hasMatch(raw)
      ? raw.toLowerCase().replaceAll('_', '-')
      : raw;
  return (language: code, team: clean(team, 200));
}

/// Keep every source row selectable, but count a chapter shared by several
/// translations only once in the language and overall totals.
class ReaderTranslations {
  ReaderTranslations(Iterable<(Object, ReaderTranslation)> rows) {
    final groups = <ReaderTranslation, Set<Object>>{};
    final distinct = <ReaderTranslation>{};
    for (final (chapter, variant) in rows) {
      _rows.add(variant);
      distinct.add(variant);
      for (final key in [
        variant,
        (language: variant.language, team: '*'),
        (language: '*', team: '*'),
      ]) {
        (groups[key] ??= {}).add(chapter);
      }
    }
    multiple = distinct.length > 1;
    options = groups.map((k, v) => MapEntry(k, v.length));
  }
  final _rows = <ReaderTranslation>[];
  late final bool multiple;
  late final Map<ReaderTranslation, int> options;

  List<int> indices(ReaderTranslation? current) => [
    for (final (i, variant) in _rows.indexed)
      if (current == null ||
          current.language == '*' ||
          current.language == variant.language &&
              (current.team == '*' || current.team == variant.team))
        i,
  ];
}
