import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml_events.dart';

import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../tracking/domain/tracker_models.dart';
import '../../tracking/domain/tracking_sync_models.dart';

const maxLibraryImportBytes = 16 * 1024 * 1024;

class LibraryImportTooLarge implements Exception {
  const LibraryImportTooLarge();
}

/// No filenames, tracker sessions, URLs or account IDs are needed to read a list.
class LibraryImportFile {
  LibraryImportFile._(this.entries, this.invalid, this.duplicates);

  final List<UserMediaState> entries;
  final int invalid;
  final int duplicates;

  static LibraryImportFile parse(Uint8List bytes) {
    if (bytes.length > maxLibraryImportBytes) {
      throw const LibraryImportTooLarge();
    }
    final text = utf8.decode(_unpack(bytes)).trim();
    final xml = text.startsWith('<');
    final source = xml ? TrackerSource.mal : TrackerSource.shikimori;
    final now = DateTime.now().toUtc();
    final entries = <String, UserMediaState>{};
    var invalid = 0;
    var duplicates = 0;
    void accept(Map<String, dynamic> row) {
      if (entries.length + duplicates + invalid >= 20000) {
        throw const LibraryImportTooLarge();
      }
      try {
        final state = _entry(row, source, now);
        final key = state.identity.localId;
        if (entries.containsKey(key)) {
          duplicates++;
        } else {
          entries[key] = state;
        }
      } on FormatException {
        invalid++;
      }
    }

    if (xml) {
      _readMal(text, accept);
    } else {
      final data = jsonDecode(text);
      if (data is! List) throw const FormatException();
      for (final row in data) {
        accept(row is Map<String, dynamic> ? row : const {});
      }
    }
    if (entries.isEmpty) throw const FormatException();
    return LibraryImportFile._(
      List.unmodifiable(entries.values),
      invalid,
      duplicates,
    );
  }
}

// Keep only one XML row in memory. Validate the entire document before preview.
void _readMal(String text, void Function(Map<String, dynamic>) accept) {
  final path = <String>[];
  final row = <String, String>{};
  final value = StringBuffer();
  if (text.contains('<!DOCTYPE') || text.contains('<!ENTITY')) {
    throw const FormatException();
  }
  for (final event in parseEvents(
    text,
    validateNesting: true,
    validateDocument: true,
  )) {
    if (event is XmlStartElementEvent) {
      if (path.isEmpty && event.name != 'myanimelist') {
        throw const FormatException();
      }
      if (path.length >= 16) throw const FormatException();
      if (event.isSelfClosing) continue;
      path.add(event.name);
      if (path.length == 2) row.clear();
      if (path.length == 3) value.clear();
    } else if (event is XmlEndElementEvent) {
      if (path.length == 3) row[path.last] = value.toString().trim();
      if (path.length == 2 && (path.last == 'anime' || path.last == 'manga')) {
        accept({...row, 'target_type': path.last});
      }
      path.removeLast();
    } else if (path.length == 3 && event is XmlTextEvent) {
      value.write(event.value);
    } else if (path.length == 3 && event is XmlCDATAEvent) {
      value.write(event.value);
    }
  }
}

String _string(Object? value) => value is String ? value.trim() : '';

int _count(Object? value) {
  if (value == null || value == '') return 0;
  final n = int.tryParse('$value', radix: 10);
  if (n == null || n < 0 || n > 2147483647) throw const FormatException();
  return n;
}

DateTime? _date(Object? raw) {
  final s = _string(raw);
  if (s.length != 10 || s.startsWith('0000')) return null;
  final date = DateTime.tryParse(s);
  if (date == null || !date.toIso8601String().startsWith(s)) return null;
  return date;
}

UserMediaState _entry(
  Map<String, dynamic> row,
  TrackerSource source,
  DateTime now,
) {
  final mal = source == TrackerSource.mal;
  final hasEpisodes = row['episodes'] != null;
  final hasChapters = row['chapters'] != null || row['volumes'] != null;
  final manga = switch (_string(row['target_type']).toLowerCase()) {
    'anime' => false,
    'manga' || 'ranobe' => true,
    // Some third-party sites only include the progress fields for that kind.
    '' when !mal && hasEpisodes != hasChapters => hasChapters,
    _ => throw const FormatException(),
  };
  final id = _count(
    !mal
        ? row['target_id']
        : manga
        ? row['manga_mangadb_id'] ?? row['series_mangadb_id']
        : row['series_animedb_id'],
  );
  if (id == 0) throw const FormatException();
  final title = _string(
    mal ? row['series_title'] ?? row['manga_title'] : row['target_title'],
  );
  final ru = mal ? '' : _string(row['target_title_ru']);
  if (title.isEmpty && ru.isEmpty) throw const FormatException();

  final rawStatus = row[mal ? 'my_status' : 'status'];
  final status = switch ('$rawStatus'.trim().toLowerCase().replaceAll(
    RegExp('[ _-]'),
    '',
  )) {
    '1' || 'watching' || 'reading' || 'current' => AniListListStatus.current,
    '2' || 'completed' => AniListListStatus.completed,
    '3' || 'onhold' || 'paused' => AniListListStatus.paused,
    '4' || 'dropped' => AniListListStatus.dropped,
    '6' ||
    'planned' ||
    'planning' ||
    'plantowatch' ||
    'plantoread' => AniListListStatus.planning,
    'rewatching' || 'rereading' || 'repeating' => AniListListStatus.repeating,
    _ => throw const FormatException(),
  };
  final repeating =
      mal &&
      (manga
              ? row['my_rereading'] ?? row['my_rereadingg']
              : row['my_rewatching']) ==
          '1';
  final progress = _count(
    mal
        ? row[manga ? 'my_read_chapters' : 'my_watched_episodes']
        : row[manga ? 'chapters' : 'episodes'],
  );
  final scoreValue = row[mal ? 'my_score' : 'score'];
  final score = scoreValue == null || scoreValue == ''
      ? 0.0
      : double.tryParse('$scoreValue');
  if (score == null || !score.isFinite || score < 0 || score > 10) {
    throw const FormatException();
  }
  final total = !mal
      ? 0
      : _count(
          manga
              ? row['manga_chapters'] ?? row['series_chapters']
              : row['series_episodes'],
        );
  final volumes = mal && manga
      ? _count(row['manga_volumes'] ?? row['series_volumes'])
      : 0;
  final format = mal ? _string(row['series_type'] ?? row['manga_type']) : '';
  final provider = source.name;
  final media = MediaItem(
    id: manga ? '$provider:manga:$id' : '$provider:$id',
    type: manga ? MediaType.manga : MediaType.anime,
    title: title.isEmpty ? ru : title,
    originalTitle: ru,
    aliases: ru.isNotEmpty && title.isNotEmpty ? [ru] : const [],
    overview: '',
    year: 0,
    posterUrl: '',
    backdropUrl: '',
    rating: 0,
    genres: const [],
    statusLabel: '',
    episodeCount: total == 0 ? null : total,
    sourceProvider: source.label,
    externalIds: {
      provider: '$id',
      if (manga) 'anilist_type': 'MANGA',
      if (volumes > 0) 'volumes': '$volumes',
    },
  );
  return UserMediaState(
    identity: MediaIdentity.fromExternalIds(
      media.externalIds,
      mediaId: media.id,
    ),
    mediaItem: media,
    status: repeating ? AniListListStatus.repeating : status,
    progress: progress,
    progressVolumes: manga
        ? _count(row[mal ? 'my_read_volumes' : 'volumes'])
        : 0,
    repeat: _count(
      mal
          ? row[manga ? 'my_times_read' : 'my_times_watched']
          : row['rewatches'],
    ),
    score: score == 0 ? null : score,
    notes: _string(row[mal ? 'my_comments' : 'text']),
    format: format.isEmpty ? null : format.toUpperCase().replaceAll(' ', '_'),
    startedAt: mal ? _date(row['my_start_date']) : null,
    completedAt: mal ? _date(row['my_finish_date']) : null,
    createdAt: now,
    updatedAt: now,
    source: source,
  );
}

// Use the streaming Dart inflater on every platform so the limit is enforced
// during decompression, even for an archive with a forged size in its trailer.
Uint8List _unpack(Uint8List bytes) {
  if (bytes.length < 2 || bytes[0] != 31 || bytes[1] != 139) return bytes;
  if (bytes.length < 18 || bytes[2] != 8) throw const FormatException();
  final footer = ByteData.sublistView(bytes, bytes.length - 8);
  final size = footer.getUint32(4, Endian.little);
  if (size > maxLibraryImportBytes) throw const LibraryImportTooLarge();
  final output = _BoundedOutput();
  const GZipDecoderWeb().decodeStream(InputMemoryStream(bytes), output);
  final data = output.getBytes();
  if (data.length != size ||
      getCrc32(data) != footer.getUint32(0, Endian.little)) {
    throw const FormatException();
  }
  return data;
}

class _BoundedOutput extends OutputMemoryStream {
  void _check(int additional) {
    if (length + additional > maxLibraryImportBytes) {
      throw const LibraryImportTooLarge();
    }
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }
}
