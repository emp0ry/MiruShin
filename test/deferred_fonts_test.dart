import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_fonts.dart';
import 'package:mirushin/app/theme/deferred_fonts.dart';
import 'package:mirushin/features/reader/reader_document.dart';
import 'package:mirushin/features/reader/reader_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Bundle extends CachingAssetBundle {
  _Bundle(this.lists, {this.failures = 0});

  final Object? lists;
  int failures;
  final List<String> loaded = [];

  @override
  Future<ByteData> load(String key) async {
    if (key == DeferredFonts.manifest) {
      if (lists == null) throw FlutterError('404');
      return ByteData.sublistView(utf8.encode(jsonEncode(lists)));
    }
    if (failures > 0) {
      failures--;
      throw FlutterError('offline');
    }
    loaded.add(key);
    return ByteData(1);
  }
}

Map<String, Object> _family(String name, [int files = 1]) => {
  'family': name,
  'fonts': [
    for (var i = 0; i < files; i++) {'asset': '$name-$i'},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  final lists = {
    'common': [
      _family('Noto Sans'),
      _family(AppFonts.rounded, 3),
      _family('Noto Sans SC'),
    ],
    'regional': [_family('Noto Sans KR'), _family('Noto Sans TC')],
  };
  (DeferredFonts, List<String>) make(_Bundle bundle) {
    final families = <String>[];
    return (
      DeferredFonts(
        bundle: bundle,
        register: (family, files) async =>
            families.add('$family ${files.length}'),
        retryDelays: const [Duration.zero, Duration.zero],
      ),
      families,
    );
  }

  test('common faces load in order and regional ones only on demand', () async {
    final (fonts, families) = make(_Bundle(lists));
    fonts.want(['Noto Sans KR', 'Noto Sans SC']);
    await fonts.start();
    await fonts.idle;
    expect(families, [
      'Noto Sans 1',
      '${AppFonts.rounded} 3',
      'Noto Sans SC 1',
      'Noto Sans KR 1',
    ]);
    fonts.want(['Noto Sans TC', 'Noto Sans KR']);
    await fonts.idle;
    expect(families.last, 'Noto Sans TC 1');
    expect(families, hasLength(5));
  });

  test('a Japanese start waits for its primary face', () async {
    final (fonts, families) = make(_Bundle(lists));
    await fonts.start(japanese: true);
    expect(families.first, '${AppFonts.rounded} 3');
    await fonts.idle;
    expect(families, hasLength(3));
  });

  test('a failed download is repeated and does not stop the others', () async {
    final (fonts, families) = make(_Bundle(lists, failures: 2));
    await fonts.start();
    await fonts.idle;
    expect(families, hasLength(3));

    final (offline, some) = make(_Bundle(lists, failures: 3));
    await offline.start(japanese: true);
    await offline.idle;
    expect(some, ['Noto Sans 1', 'Noto Sans SC 1']);
  });

  test('a build with the full font manifest loads nothing', () async {
    final (fonts, families) = make(_Bundle(null));
    await fonts.start(japanese: true);
    fonts.want(['Noto Sans KR']);
    await fonts.idle;
    expect(families, isEmpty);
  });

  testWidgets('an open novel keeps its place when a font arrives', (t) async {
    SharedPreferences.setMockInitialValues({});
    final blocks = [
      for (var i = 0; i < 60; i++) NovelBlock.plain('Part $i ' * 60),
    ];
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: AddonPageReader(
          title: 'Novel',
          count: blocks.length,
          rtl: false,
          asText: true,
          initialPage: 30,
          document: ReaderDocument(blocks: blocks),
          read: (_) async => throw StateError('No image'),
          onPage: (_) async {},
        ),
      ),
    );
    await t.pumpAndSettle();
    Rect part(int i) => t.getRect(
      find.byWidgetPredicate(
        (w) =>
            w is SelectableText &&
            (w.data ?? w.textSpan!.toPlainText()).startsWith('Part $i '),
      ),
    );
    final before = part(30);
    await t.runAsync(() async {
      final loader = FontLoader(AppFonts.primary)
        ..addFont(rootBundle.load('assets/fonts/Rubik.ttf'));
      await loader.load();
    });
    await t.pumpAndSettle();
    final after = part(30);
    expect(after.height, lessThan(before.height * .9));
    expect(after.top, closeTo(before.top, 2));
    // The pages were measured again, so the next part starts right below.
    expect(part(31).top - after.bottom, inInclusiveRange(0, 40));
    await t.pumpWidget(const SizedBox());
  });
}
