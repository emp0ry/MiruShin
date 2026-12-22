import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/catalog/application/catalog_repository.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _anime = MediaItem(
  id: 'anilist:1',
  title: 'Quiet Harbor',
  originalTitle: '',
  overview: 'A fixture.',
  type: MediaType.anime,
  year: 2026,
  posterUrl: '',
  backdropUrl: '',
  rating: 8.2,
  genres: ['Drama'],
  sourceProvider: 'AniList',
  externalIds: {
    'anilist': '1',
    'anilist_type': 'ANIME',
    'anilist_is_adult': 'false',
  },
  statusLabel: 'FINISHED',
);

class _Catalog implements CatalogRepository {
  @override
  Future<MediaItem?> details(String id) async => _anime;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('details open while the local library cannot be used', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'catalog.mode': 'anilist'});
    final database = CanonicalLibraryDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    // Every read and write of a title fails, as with a damaged file.
    await database.customStatement('PRAGMA foreign_keys = OFF');
    for (final table in [
      'media_alias_records',
      'canonical_library_records',
      'canonical_media_records',
      'sync_cursor_records',
    ]) {
      await database.customStatement('DROP TABLE $table');
    }
    final container = ProviderContainer(
      overrides: [
        canonicalLibraryDatabaseProvider.overrideWithValue(database),
        catalogRepositoryProvider(
          CatalogMode.anilist,
        ).overrideWithValue(_Catalog()),
      ],
    );
    addTearDown(container.dispose);

    final item = await container.read(mediaDetailsProvider('anilist:1').future);
    expect(item?.title, 'Quiet Harbor');
  });
}
