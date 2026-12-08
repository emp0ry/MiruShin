import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:image/image.dart' as image;
import 'package:mirushin/features/profile/presentation/widgets/anilist_rich_text.dart';
import 'package:mirushin/shared/utils/anilist_markup.dart';

void main() {
  test(
    'renders centered, linked images and keeps titled spoilers collapsed',
    () {
      final markup = AniListMarkup.parse('''
<center>img(https://example.com/header.png)
[img60%(https://example.com/card)](https://example.com/collection )~!{Hidden section}
[An example challenge](/forum/thread/12) and **details**.
!~
</center>
''');
      final document = html.parseFragment(markup.html);
      final center = document.querySelector('center')!;
      expect(center.querySelectorAll('img'), hasLength(2));
      final linked = center.querySelector('a img')!;
      expect(linked.attributes['src'], 'https://example.com/card');
      expect(linked.attributes['style'], 'width:60%;max-width:100%');
      expect(
        linked.parent!.attributes['href'],
        'https://example.com/collection',
      );
      final spoiler = center.querySelector('details')!;
      expect(spoiler.attributes, isNot(contains('open')));
      expect(spoiler.querySelector('summary')!.text, 'Hidden section');
      expect(
        spoiler.querySelector('a')!.attributes['href'],
        'https://anilist.co/forum/thread/12',
      );
      expect(spoiler.querySelector('strong')!.text, 'details');
      expect(markup.previewText, isNot(contains('An example challenge')));
    },
  );

  test('removes unsafe elements, attributes and image destinations', () {
    final markup = AniListMarkup.parse('''
<script>ignored</script>

<iframe src="https://example.com/frame"></iframe>

<a href="javascript:ignored()" onclick="ignored()">Link label</a>
<img src="file:///private/local.png" alt="Local image">
<img src="https://127.0.0.1/image.png" alt="Private image">
<img src="https://example.com/a.png" srcset="https://example.org/b.png" style="background-image:url(https://example.org/c.png)" onload="ignored()">
<details open><summary>Closed</summary><p>Body</p></details>
<div rel="spoiler">Hidden</div>
''');
    final document = html.parseFragment(markup.html);
    expect(document.querySelectorAll('script, iframe'), isEmpty);
    expect(document.querySelector('a')!.attributes, isEmpty);
    expect(document.querySelector('a')!.text, 'Link label');
    expect(document.querySelectorAll('img'), hasLength(1));
    expect(document.querySelector('img')!.attributes, {
      'src': 'https://example.com/a.png',
    });
    final details = document.querySelectorAll('details');
    expect(details, hasLength(2));
    expect(details.first.attributes, isEmpty);
    expect(details.last.querySelector('summary')!.text, 'Spoiler');
    expect(markup.previewText, isNot(contains('Hidden')));
  });

  test(
    'rejects vector media and oversized dimensions before preview decoding',
    () async {
      await expectLater(
        decodeAniListImagePreview(
          Uint8List.fromList(
            '<svg xmlns="http://www.w3.org/2000/svg"/>'.codeUnits,
          ),
        ),
        throwsFormatException,
      );
      final oversized = ByteData(24)
        ..setUint32(0, 0x89504e47)
        ..setUint32(4, 0x0d0a1a0a)
        ..setUint32(12, 0x49484452)
        ..setUint32(16, 8192)
        ..setUint32(20, 8192);
      await expectLater(
        decodeAniListImagePreview(oversized.buffer.asUint8List()),
        throwsFormatException,
      );
    },
  );

  test('decodes only the first frame of an animated image', () async {
    final red = image.Image(width: 2, height: 2)
      ..clear(image.ColorRgb8(255, 0, 0));
    final blue = image.Image(width: 2, height: 2)
      ..clear(image.ColorRgb8(0, 0, 255));
    final encoder = image.GifEncoder(quantizerType: image.QuantizerType.octree)
      ..addFrame(red)
      ..addFrame(blue);
    final bytes = encoder.finish()!;
    final source = await ui.instantiateImageCodec(bytes);
    expect(source.frameCount, 2);
    source.dispose();
    final preview = await decodeAniListImagePreview(bytes);
    final pixels = (await preview.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    expect(
      [pixels.getUint8(0), pixels.getUint8(1), pixels.getUint8(2)],
      [255, 0, 0],
    );
    preview.dispose();
  });
}
