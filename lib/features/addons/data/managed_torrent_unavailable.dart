import '../protocol/torrent_source.dart';

class ManagedTorrentEngine {
  bool get available => false;

  Future<TorrentCompanion?> start() async => null;

  Future<void> close() async {}
}
