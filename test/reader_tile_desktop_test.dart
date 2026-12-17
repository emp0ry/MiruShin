@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mirushin/features/reader/reader_tile_desktop.dart';

void main() {
  test(
    'desktop worker draws adjacent regions in order and rejects invalid input',
    () async {
      final page = img.Image(width: 4, height: 10000);
      page.setPixelRgb(0, 2048, 20, 0, 0);
      page.setPixelRgb(0, 4095, 90, 0, 0);
      final bytes = img.encodePng(page);
      final worker = DesktopReaderTiles();
      addTearDown(worker.dispose);
      final bands = await Future.wait([
        worker.crop(bytes, 0, 2048, 4),
        worker.crop(bytes, 2048, 2048, 4),
      ]);
      final first = img.decodePng(bands.first)!,
          second = img.decodePng(bands.last)!;
      expect(first.height, 2048);
      expect(second.getPixel(0, 0).r, 20);
      expect(second.getPixel(0, 2047).r, 90);
      await expectLater(worker.crop(bytes, 9999, 2, 4), throwsFormatException);
      await expectLater(
        worker.crop(bytes.sublist(0, 9), 0, 2, 4),
        throwsFormatException,
      );
      final jpeg = img.encodeJpg(page);
      expect(img.decodePng(await worker.crop(jpeg, 90, 25, 4))!.height, 25);
      worker.dispose();
      await expectLater(worker.crop(bytes, 4, 6, 4), throwsStateError);
    },
  );
}
