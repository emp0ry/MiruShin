String humanReadableMediaStatus(String raw) {
  final String value = raw.trim();
  if (value.isEmpty || value == 'AniList' || value == 'TMDB') return '';

  return switch (value.toUpperCase()) {
    'RELEASING' => 'Releasing',
    'FINISHED' => 'Finished',
    'NOT_YET_RELEASED' => 'Not Yet Released',
    'CANCELLED' => 'Cancelled',
    'HIATUS' => 'On Hiatus',
    _ => _titleCaseStatus(value),
  };
}

String mediaStatusOrFallback(String raw) {
  final String readable = humanReadableMediaStatus(raw);
  return readable.isEmpty ? raw.trim() : readable;
}

String _titleCaseStatus(String value) {
  if (!value.contains('_')) return value;
  return value
      .split('_')
      .where((String part) => part.isNotEmpty)
      .map((String part) {
        final String lower = part.toLowerCase();
        return '${lower[0].toUpperCase()}${lower.substring(1)}';
      })
      .join(' ');
}

String mediaFormatLabel(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return '';
  return switch (value.toUpperCase()) {
    'TV' => 'TV',
    'TV_SHORT' => 'TV Short',
    'MOVIE' => 'Movie',
    'SPECIAL' => 'Special',
    'OVA' => 'OVA',
    'ONA' => 'ONA',
    'MUSIC' => 'Music',
    'MANGA' => 'Manga',
    'NOVEL' => 'Novel',
    'ONE_SHOT' => 'One Shot',
    _ =>
      value
          .split(RegExp(r'[_\s]+'))
          .where((part) => part.isNotEmpty)
          .map((part) {
            if (part.length <= 3 && part.toUpperCase() == part) return part;
            final lower = part.toLowerCase();
            return '${lower[0].toUpperCase()}${lower.substring(1)}';
          })
          .join(' '),
  };
}

String mediaCountryLabel(String raw) {
  final value = raw.trim();
  return switch (value.toUpperCase()) {
    'JP' => 'Japan',
    'CN' => 'China',
    'KR' => 'South Korea',
    'TW' => 'Taiwan',
    'HK' => 'Hong Kong',
    'US' => 'United States',
    'FR' => 'France',
    'GB' => 'United Kingdom',
    'CA' => 'Canada',
    'DE' => 'Germany',
    'TH' => 'Thailand',
    'ID' => 'Indonesia',
    'VN' => 'Vietnam',
    _ => value.length == 2 ? 'Other country' : value,
  };
}
