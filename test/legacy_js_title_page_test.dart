import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/data/legacy_js_title_page.dart';

void main() {
  const base = 'https://video.example.org';
  const config = {'readySelector': '.episodes,#player', 'formPath': '/player/'};
  const url = '$base/show/123.html';

  test('rendering is opt-in and scoped to the selected title and form', () {
    expect(LegacyJsTitlePage.forSelection(base, url, null), isNull);
    for (final host in ['localhost', '127.0.0.1', 'private.local', '[::1]']) {
      final origin = 'https://$host';
      expect(
        LegacyJsTitlePage.forSelection(origin, '$origin/show', config),
        isNull,
      );
    }
    final page = LegacyJsTitlePage.forSelection(
      base,
      '$url?episode=1#foo',
      config,
    )!;
    expect(page.handles(Uri.parse(url), 'GET'), isTrue);
    expect(page.handles(Uri.parse('$base/player/'), 'POST'), isTrue);
    expect(page.handles(Uri.parse('$base/player/'), 'GET'), isFalse);
    expect(page.handles(Uri.parse(url), 'POST'), isFalse);
    expect(page.handles(Uri.parse('$base/another'), 'GET'), isFalse);
    expect(
      page.handles(Uri.parse('https://other.example.org/player/'), 'POST'),
      isFalse,
    );
  });

  test(
    'rejects foreign pages, script-like selectors and off-site form URLs',
    () {
      for (final selected in [
        'http://video.example.org/show',
        'https://video.example.org:444/show',
        'https://video.example.org@other.example.org/show',
        'https://other.example.org@video.example.org/show',
        'data:text/html,hi',
        '$base/player/',
      ]) {
        expect(LegacyJsTitlePage.forSelection(base, selected, config), isNull);
      }
      for (final changes in [
        {'formPath': '//other.example.org/'},
        {'formPath': '/some/../form/'},
        {'readySelector': '#foo; alert(0)'},
        {'readySelector': 'body'},
      ]) {
        expect(
          LegacyJsTitlePage.forSelection(base, url, {...config, ...changes}),
          isNull,
        );
      }
    },
  );

  test('only the same title and form can share an episode listing', () {
    final page = LegacyJsTitlePage.forSelection(base, url, config)!;
    expect(page.ready, isFalse);
    expect(
      page.matches(
        LegacyJsTitlePage.forSelection(base, '$url?episode=3', config),
      ),
      isTrue,
    );
    expect(
      page.matches(LegacyJsTitlePage.forSelection(base, '$base/other', config)),
      isFalse,
    );
    expect(
      page.matches(
        LegacyJsTitlePage.forSelection(base, url, {
          ...config,
          'formPath': '/different',
        }),
      ),
      isFalse,
    );
    expect(page.matches(null), isFalse);
  });

  test('no form before document load or after closing a session', () async {
    final page = LegacyJsTitlePage.forSelection(base, url, config)!;
    await expectLater(page.request(page.form, 'POST', 'a=1'), throwsStateError);
    await page.dispose();
    await expectLater(page.request(page.title, 'GET', null), throwsStateError);
  });
}
