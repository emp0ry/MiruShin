import '../../../core/cache/metadata_cache_store.dart';

/// Preference-backed stand-in for the browser index in VM unit tests.
class RussianBucketStore extends MetadataCacheStore {
  const RussianBucketStore();
  Future<void> update(
    String key,
    void Function(Map<String, dynamic>) change,
  ) async {
    final values = await read(key) ?? <String, dynamic>{};
    change(values);
    await write(key, values);
  }
}
