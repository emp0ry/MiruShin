import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/addon_shortcut.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'saved matches stay local to an installation and canonical media',
    () async {
      SharedPreferences.setMockInitialValues({});
      AddonShortcut choose(String media, String config) => AddonShortcut(
        media,
        'source',
        Uri.parse('https://demo.example/$config/manifest.json'),
      );
      final choice = choose('mal:4', 'private');
      await choice.save('series', 'tt123456', false);
      expect(await choose('mal:4', 'private').read(), [
        'series',
        'tt123456',
        's',
      ]);
      expect(choice.key, isNot(contains('private')));
      expect(await choose('mal:4', 'different').read(), isNull);
      expect(await choose('mal:manga:4', 'private').read(), isNull);
      await choice.remove();
      await choice.save(
        'series',
        'https://demo.example/temporary?token=test',
        true,
      );
      expect(await choice.read(), isNull);
    },
  );
}
