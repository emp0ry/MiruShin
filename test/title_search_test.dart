import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:mirushin/shared/utils/title_search.dart';

void main() {
  List<String> matches(String query, List<String> titles) =>
      TitleSearch(query).ranked(titles, titles: (title) => [title]);

  test('matches edits and swapped neighbors in both alphabets', () {
    for (final typo in ['Bule Box', 'blueboxx', 'Ble Box', 'Bluu Box']) {
      expect(matches(typo, ['Blue Box', 'Blue Lock']), ['Blue Box']);
      expect(TitleSearch(typo).correction(['Blue Box']), 'Blue Box');
    }
    expect(TitleSearch('Нарута').correction(['Наруто']), 'Наруто');
    expect(matches('Bule Box', ['Blue Box – Season 2']), isNotEmpty);
    expect(matches('Нарута', ['Наруто. Ураганные хроники']), isNotEmpty);
    expect(matches('Atatck on Ttan', ['Attack on Titan']), isNotEmpty);
    expect(matches('blxy box', ['Blue Box']), isEmpty);
  });

  test('handles punctuation, Russian yo and a swapped keyboard layout', () {
    expect(matches('ежик в тумане', ['Ёжик — в тумане!']), isNotEmpty);
    expect(matches('re zero', ['Re:Zero']), isNotEmpty);
    expect(TitleSearch('Yfhenj').correction(['Наруто']), 'Наруто');
    expect(TitleSearch('Идгу Ищч').correction(['Blue Box']), 'Blue Box');
    expect(matches('ブルー', ['ブルーボックス']), isNotEmpty);
  });

  test('short terms and season numbers cannot be corrected', () {
    expect(matches('фыжэ', ['as', 'Alias', 'Alaska']), isEmpty);
    expect(matches('cat', ['car', 'cats']), ['cats']);
    expect(matches('ナルト', ['ナルト', 'ナトル']), ['ナルト']);
    expect(matches('12', ['12', '123', '112']), ['12']);
    for (final term in ['Blue Box 2', 'Bule Box 2']) {
      expect(matches(term, ['Blue Box', 'Blue Box 20', 'Blue Box 3']), isEmpty);
    }
    expect(TitleSearch('Bule Box 2').correction(['Blue Box 2']), 'Blue Box 2');
    expect(TitleSearch('Blue Box 2').correction(['Blue Box 1']), isNull);
    expect(TitleSearch('Blue Box').correction(['Blue Box 1']), isNull);
    expect(TitleSearch('x' * 1000).canCorrect, isFalse);
  });

  test(
    'orders matches stably, keeps metadata literal and retains remote hits',
    () {
      const names = [
        'Naruta',
        'My Naruto',
        'Naruto B',
        'Bleach',
        'Naruto A',
        'Naruto',
      ];
      final search = TitleSearch('naruto');
      expect(matches('naruto', names), [
        'Naruto',
        'Naruto B',
        'Naruto A',
        'My Naruto',
        'Naruta',
      ]);
      expect(
        search
            .ranked(names, titles: (name) => [name], keepUnmatched: true)
            .last,
        'Bleach',
      );
      expect(search.correction(names), isNull);
      expect(search.correction(['Naruta', 'Naruto A']), isNull);
      expect(
        TitleSearch('drama').ranked(
          ['Drmaa', 'Drama'],
          titles: (_) => [],
          metadata: (tag) => [tag],
        ),
        ['Drama'],
      );
    },
  );

  test('native, translated and cached titles remain searchable', () {
    final item = MediaItem.fromJson({
      'title': 'Blue Box',
      'originalTitle': 'Ao no Hako',
      'aliases': ['Blue Container'],
      'externalIds': {'anilist_title_native': 'アオのハコ'},
    });
    for (final query in [
      'Blue Box',
      'Ao no Hkao',
      'Blue Container',
      'アオのハコ',
      'Голубая шкатлука',
    ]) {
      expect(
        TitleSearch(query).ranked([
          item,
        ], titles: (item) => searchTitles(item, russian: 'Голубая шкатулка')),
        [item],
      );
    }
  });
}
