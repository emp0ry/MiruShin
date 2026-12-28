import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_clipboard.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';

void main() {
  test('pairs exactly one json manifest and one js script in either order', () {
    final LegacyJsAddonClipboardFile manifest = LegacyJsAddonClipboardFile(
      name: 'sampleanime.JSON',
      bytes: Uint8List.fromList(<int>[1]),
    );
    final LegacyJsAddonClipboardFile script = LegacyJsAddonClipboardFile(
      name: 'sampleanime.js',
      bytes: Uint8List.fromList(<int>[2]),
    );

    final LegacyJsLocalAddonFiles files = LegacyJsLocalAddonFiles.fromFiles(
      <LegacyJsAddonClipboardFile>[script, manifest],
    );

    expect(files.manifest, same(manifest));
    expect(files.script, same(script));
  });

  test('rejects extra, missing, duplicate, or unrelated clipboard files', () {
    LegacyJsAddonClipboardFile file(String name) =>
        LegacyJsAddonClipboardFile(name: name, bytes: Uint8List(0));

    for (final List<LegacyJsAddonClipboardFile> files
        in <List<LegacyJsAddonClipboardFile>>[
          <LegacyJsAddonClipboardFile>[file('addon.json')],
          <LegacyJsAddonClipboardFile>[file('addon.json'), file('other.json')],
          <LegacyJsAddonClipboardFile>[file('addon.js'), file('other.js')],
          <LegacyJsAddonClipboardFile>[file('addon.json'), file('notes.txt')],
          <LegacyJsAddonClipboardFile>[
            file('addon.json'),
            file('addon.js'),
            file('notes.txt'),
          ],
        ]) {
      expect(
        () => LegacyJsLocalAddonFiles.fromFiles(files),
        throwsA(isA<LegacyJsAddonException>()),
      );
    }
  });
}
