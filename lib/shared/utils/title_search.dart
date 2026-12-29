import '../models/media_item.dart';

/// Search-only aliases. Never use a spelling match to link provider records.
Iterable<String> searchTitles(MediaItem item, {String? russian}) => {
  item.title,
  item.originalTitle,
  ...item.aliases,
  ?item.externalIds['anilist_title_romaji'],
  ?item.externalIds['anilist_title_english'],
  ?item.externalIds['anilist_title_native'],
  ?russian,
};

enum _Match { exact, prefix, substring, layout, oneEdit, twoEdits, none }

/// A single query shared by all rows of an already sorted collection.
class TitleSearch {
  TitleSearch(String query) : _raw = query.trim().toLowerCase();

  final String _raw;
  late final String _normalized = _normalize(_raw);
  late final String _compact = _normalized.replaceAll(' ', '');
  late final List<int> _letters = _compact.runes.toList();
  late final String? _layout = _otherLayout(_raw);
  late final int _limit = _letters.length >= 10 ? 2 : 1;
  late final int _wordCount = _normalized.split(' ').length;
  late final bool canCorrect =
      _letters.length >= 4 &&
      _letters.length <= 96 &&
      _letter.allMatches(_compact).take(4).length == 4;
  static final _separator = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);
  static final _letter = RegExp(r'\p{L}', unicode: true);
  static final _digits = RegExp(r'\d+');

  static String _normalize(String text) => text
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(_separator, ' ')
      .trim();

  static String? _otherLayout(String query) {
    const en = "qwertyuiop[]asdfghjkl;'zxcvbnm,.";
    const ru = 'йцукенгшщзхъфывапролджэячсмитьбю';
    final latin = RegExp('[a-z]').hasMatch(query);
    if (latin == RegExp('[а-яё]').hasMatch(query)) return null;
    final (from, to) = latin ? (en, ru) : (ru, en);
    final converted = StringBuffer();
    for (final char in query.split('')) {
      final index = from.indexOf(char);
      converted.write(index < 0 ? char : to[index]);
    }
    final layout = _normalize(converted.toString());
    // Several Cyrillic letters are punctuation keys on a Latin keyboard.
    return _letter.allMatches(layout).take(4).length == 4 ? layout : null;
  }

  /// Preserve the selected sort within each group. Metadata keeps its
  /// original literal search, including short genre and format codes.
  List<T> ranked<T>(
    Iterable<T> sorted, {
    required Iterable<String> Function(T) titles,
    Iterable<String> Function(T)? metadata,
    bool keepUnmatched = false,
  }) {
    final groups = [for (final _ in _Match.values) <T>[]];
    for (final row in sorted) {
      var best = _Match.none;
      for (final title in titles(row)) {
        final match = _match(title);
        if (match.index < best.index) best = match;
        if (best == _Match.exact) break;
      }
      if (best.index > _Match.substring.index &&
          metadata != null &&
          metadata(row).any((s) => s.toLowerCase().contains(_raw))) {
        best = _Match.substring;
      }
      if (keepUnmatched || best != _Match.none) groups[best.index].add(row);
    }
    return [for (final group in groups) ...group];
  }

  /// Suggest only a complete known spelling. A literal hit wins even if a
  /// different alias happens to be just one edit away.
  String? correction(Iterable<String> titles) {
    if (!canCorrect) return null;
    var best = _Match.none;
    String? suggestion;
    for (final title in titles) {
      final match = _match(title, whole: true);
      if (match.index <= _Match.substring.index) return null;
      if (match.index < best.index) {
        best = match;
        suggestion = title.trim();
      }
    }
    return suggestion;
  }

  _Match _match(String title, {bool whole = false}) {
    if (title.isEmpty) return _Match.none;
    if (_normalized.isEmpty) {
      return title.toLowerCase().contains(_raw)
          ? _Match.substring
          : _Match.none;
    }
    final value = _normalize(title);
    if (_normalized == value) return _Match.exact;
    if (_contains(value, _normalized)) {
      return value.startsWith(_normalized) ? _Match.prefix : _Match.substring;
    }
    if (!canCorrect) return _Match.none;
    final compact = value.replaceAll(' ', '');
    if (compact == _compact) return _Match.exact;
    if (_layout case final layout?) {
      if (layout == value || (!whole && _contains(value, layout))) {
        return _Match.layout;
      }
    }
    var best = _distance(compact);
    if (!whole && best == _Match.none && value.contains(' ')) {
      // Match a phrase inside a longer title without dropping words or
      // numbers from the user's query.
      final words = value.split(' ');
      for (var i = 0; i + _wordCount <= words.length; i++) {
        final phrase = _wordCount == 1
            ? words[i]
            : words.getRange(i, i + _wordCount).join();
        final match = _distance(phrase);
        if (match.index < best.index) best = match;
        if (best == _Match.oneEdit) break;
      }
    }
    return best;
  }

  static bool _contains(String text, String query) {
    if (query.isEmpty) return false;
    if (!_digits.hasMatch(query)) return text.contains(query);
    // In particular, "Season 2" must not select "Season 20".
    for (final hit in query.allMatches(text)) {
      if (hit.start > 0 &&
          _digit(query.codeUnitAt(0)) &&
          _digit(text.codeUnitAt(hit.start - 1))) {
        continue;
      }
      if (hit.end < text.length &&
          _digit(query.codeUnitAt(query.length - 1)) &&
          _digit(text.codeUnitAt(hit.end))) {
        continue;
      }
      return true;
    }
    return false;
  }

  _Match _distance(String value) {
    if ((value.length - _compact.length).abs() > _limit) return _Match.none;
    final target = value.runes.toList();
    if (target.length < 4) return _Match.none;
    if (_within(target, 0, 0, 1)) return _Match.oneEdit;
    if (_limit == 2 && _within(target, 0, 0, 2)) return _Match.twoEdits;
    return _Match.none;
  }

  static bool _digit(int c) => c >= 48 && c <= 57;

  // Branch only at a mismatch, at most twice. Never insert, remove, move
  // or substitute a digit, even when the rest of the title is very long.
  bool _within(List<int> target, int i, int j, int edits) {
    if (((_letters.length - i) - (target.length - j)).abs() > edits) {
      return false;
    }
    while (i < _letters.length &&
        j < target.length &&
        _letters[i] == target[j]) {
      i++;
      j++;
    }
    if (i == _letters.length && j == target.length) return true;
    if (edits == 0) return false;
    final left = i < _letters.length && !_digit(_letters[i]);
    final right = j < target.length && !_digit(target[j]);
    return (left && right && _within(target, i + 1, j + 1, edits - 1)) ||
        (left && _within(target, i + 1, j, edits - 1)) ||
        (right && _within(target, i, j + 1, edits - 1)) ||
        (left &&
            right &&
            i + 1 < _letters.length &&
            j + 1 < target.length &&
            _letters[i] == target[j + 1] &&
            _letters[i + 1] == target[j] &&
            _within(target, i + 2, j + 2, edits - 1));
  }
}
