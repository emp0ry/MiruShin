import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../addons/domain/chapter_progress.dart';
import '../../addons/protocol/addon_download_target.dart';
import '../../addons/protocol/addon_media.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../reader/reader_document.dart';
import '../../reader/reader_repository.dart';
import '../../watch/application/resume_choice.dart';
import '../domain/download_identity.dart';
import '../domain/download_models.dart';
import 'downloads_provider.dart';

/// The same edition in the addon catalog and in Downloads. Neither the
/// library ID nor the display number identifies an edition or a translation.
typedef ReaderEdition = ({String addon, String type, String title});

extension EditionKeys on ReaderEdition {
  List<String> get identity => ['extended', addon, type, title];
  String get book => readerId(identity);
  String get checkpointKey =>
      'network_addon_reader.${base64Url.encode(utf8.encode(jsonEncode([addon, type, title])))}';

  // A few older copies only have the per-file preference. It has no
  // timestamp, so do not pick an arbitrary chapter if several are present.
  List<String>? legacyPage(
    SharedPreferences prefs,
    ReaderRepository? repo,
    Iterable<String> chapterIds,
  ) {
    if (!prefs.getKeys().any((key) => key.startsWith('downloads.reader.v1.'))) {
      return null;
    }
    final hash = downloadTitleHash(addon, type, title);
    List<String>? saved;
    for (final chapter in chapterIds) {
      final key = 'downloads.reader.v1.${downloadChapterId(hash, chapter)}';
      final page = prefs.getInt(repo?.checkpointKey(prefs, key) ?? key);
      if (page == null || page < 0) continue;
      if (saved != null) return null;
      saved = [chapter, '$page'];
    }
    return saved;
  }

  /// Reconstruct v1 keys even if the files have since been removed.
  Future<void> adoptDownloads(
    ReaderRepository repo,
    String? libraryId,
    Iterable<String> chapterIds, {
    Iterable<DownloadedEpisode> registered = const [],
  }) async {
    final hash = downloadTitleHash(addon, type, title);
    late final slots = {
      for (final chapter in chapterIds)
        readerId(downloadChapterId(hash, chapter)): readerId(chapter),
    };
    for (final id in {
      'addon:$hash',
      ?libraryId,
      for (final row in registered)
        if (row.edition == this) row.mediaId,
    }) {
      await repo.adoptDownloadedChapters(
        oldBook: readerId(['offline', id, 'network:$addon']),
        book: book,
        chapterSlots: () => slots,
      );
    }
  }
}

extension DownloadedReading on DownloadedEpisode {
  ReaderEdition? get edition {
    const prefix = 'network:';
    final title = episodeData['networkTitle'];
    final type = episodeData['networkType'];
    final chapter = episodeData['networkChapter'];
    if (kind != DownloadKind.manga ||
        !addonId.startsWith(prefix) ||
        addonId.length == prefix.length ||
        title is! String ||
        !downloadableAddonId(title) ||
        type is! String ||
        !const {'manga', 'manhwa', 'manhua'}.contains(type) ||
        chapter is! String ||
        !downloadableAddonId(chapter)) {
      return null;
    }
    return (addon: addonId.substring(prefix.length), type: type, title: title);
  }

  String get sourceChapter =>
      edition == null ? id : episodeData['networkChapter'] as String;
  List<String> get oldIdentity => ['offline', mediaId, addonId];
  String get pageKey => 'downloads.reader.v1.$id';
  int? get chapterVolume => positiveChapterNumber(episodeData['networkVolume']);
  num? get chapterNumber {
    if (kind != DownloadKind.manga) return null;
    final raw = episodeData['networkNumber'] ?? episodeData['trackerChapter'];
    return raw is num && raw.isFinite ? raw : null;
  }

  // Link the same title card only when the download was matched to a library
  // title. Never store a path or a URL to a downloaded page in the choice.
  ResumeChoice? readingChoice({
    required int page,
    required int pages,
    required double progress,
    required String next,
  }) {
    final source = edition;
    if (source == null ||
        mediaId.startsWith('addon:') ||
        media.title.trim().isEmpty) {
      return null;
    }
    final portable = episodeData['portableChapter'];
    return ResumeChoice(
      addon: source.addon,
      addonName: addonName,
      title: AddonMedia(
        {'id': source.title, 'type': source.type, 'name': media.title},
        expectedType: source.type,
        extended: true,
      ),
      extended: true,
      entry: resumeEntryKey(sourceChapter),
      number: portable is num && portable.isFinite && portable > 0
          ? portable.toDouble()
          : 0,
      label: episodeTitle,
      page: page,
      pages: pages,
      read: progress,
      next: next,
    );
  }

  Future<void> savePage(
    SharedPreferences prefs,
    ReaderRepository? repo,
    int index,
  ) async {
    final source = edition;
    if (source != null) {
      final value = [sourceChapter, '$index'];
      if (repo != null) {
        await repo.saveCheckpoint(prefs, source.checkpointKey, value);
      } else {
        await prefs.setStringList(source.checkpointKey, value);
      }
    }
    if (repo != null) {
      await prefs.setInt(repo.scoped(pageKey), index);
      await prefs.setString('$pageKey.owner', repo.owner);
    }
    await prefs.setInt(pageKey, index);
  }

  int? savedPage(SharedPreferences prefs, ReaderRepository? repo) {
    String key(String name) => repo?.checkpointKey(prefs, name) ?? name;
    final source = edition;
    if (source != null) {
      final value = prefs.getStringList(key(source.checkpointKey));
      if (value != null && value.length == 2 && value.first == sourceChapter) {
        final page = int.tryParse(value.last);
        if (page != null && page >= 0) return page;
      }
    }
    return prefs.getInt(key(pageKey));
  }
}

/// Used by the reader arrows and the Continue button. A neighbour in a
/// filtered list is not necessarily the next chapter of the same edition.
class OfflineChapters {
  OfflineChapters(
    Iterable<DownloadedEpisode> downloads,
    DownloadedEpisode current,
  ) : rows = downloads
          .where(
            (row) =>
                row.kind == DownloadKind.manga &&
                row.mediaId == current.mediaId &&
                row.addonId == current.addonId &&
                row.episodeData['networkType'] ==
                    current.episodeData['networkType'] &&
                row.episodeData['networkTitle'] ==
                    current.episodeData['networkTitle'] &&
                (row.edition == null) == (current.edition == null) &&
                row.isComplete,
          )
          .toList() {
    rows.sort((a, b) {
      final volume = a.seasonNumber.compareTo(b.seasonNumber);
      return volume != 0 ? volume : a.episodeNumber.compareTo(b.episodeNumber);
    });
    for (final row in rows) {
      final key = (row.seasonNumber, row.episodeNumber);
      if (!_ordinals.add(key)) _duplicates.add(key);
      final number = row.chapterNumber;
      if (number != null &&
          !_numbers.add((row.seasonNumber, row.chapterVolume, number))) {
        _duplicatesByNumber.add((row.seasonNumber, row.chapterVolume, number));
      }
    }
  }

  final List<DownloadedEpisode> rows;
  final _ordinals = <(int, double)>{};
  final _duplicates = <(int, double)>{};
  final _numbers = <(int, int?, num)>{};
  final _duplicatesByNumber = <(int, int?, num)>{};

  bool adjacent(int index, int delta) {
    final i = index + delta;
    if (i < 0 || i >= rows.length) return false;
    final current = rows[index], other = rows[i];
    final season = current.seasonNumber;
    if (other.episodeData['networkLanguage'] !=
            current.episodeData['networkLanguage'] ||
        other.episodeData['networkTranslation'] !=
            current.episodeData['networkTranslation'] ||
        other.seasonNumber != season ||
        other.episodeNumber != current.episodeNumber + delta ||
        _duplicates.contains((season, current.episodeNumber)) ||
        _duplicates.contains((season, other.episodeNumber))) {
      return false;
    }
    final a = current.chapterNumber, b = other.chapterNumber;
    if (a != null &&
            _duplicatesByNumber.contains((season, current.chapterVolume, a)) ||
        b != null &&
            _duplicatesByNumber.contains((season, other.chapterVolume, b))) {
      return false;
    }
    return adjacentChapterNumbers(
      a,
      b,
      delta,
      volume: current.chapterVolume,
      targetVolume: other.chapterVolume,
    );
  }
}

class OfflineReading {
  final pages = <String, int>{};
  final done = <String>{};
  String? resume;

  static Future<OfflineReading> load(
    List<DownloadedEpisode> downloads,
    ReaderRepository? repo,
  ) async {
    final state = OfflineReading();
    final prefs = await SharedPreferences.getInstance();
    final groups = <ReaderEdition?, List<DownloadedEpisode>>{};
    for (final row in downloads) {
      if (row.kind != DownloadKind.manga || !row.isComplete) continue;
      (groups[row.edition] ??= []).add(row);
    }
    DownloadedEpisode? last;
    var latest = -1;
    for (final group in groups.entries) {
      final rows = group.value;
      final source = group.key;
      final oldBook = readerId(rows.first.oldIdentity);
      final book = source?.book ?? oldBook;
      final bySlot = {for (final row in rows) readerId(row.sourceChapter): row};
      if (repo != null) {
        try {
          if (source != null) {
            await repo.adoptDownloadedChapters(
              oldBook: oldBook,
              book: book,
              chapterSlots: () => {
                for (final entry in bySlot.entries)
                  readerId(entry.value.id): entry.key,
              },
            );
          }
          await repo.ready();
          for (final slot in await repo.completedChapters(book)) {
            if (bySlot[slot] case final row?) state.done.add(row.id);
          }
          for (final point in await repo.list(
            book,
            'position',
            includeChanged: true,
          )) {
            final row = bySlot[point['slot']];
            final position = ReaderPosition.parse(point);
            if (row == null || position == null) continue;
            state.pages[row.id] = position.page;
            final changed = point['changed'] as int;
            if (changed > latest) {
              latest = changed;
              last = row;
            }
          }
        } on Object {
          // The file and profile-scoped compatibility checkpoint still work.
        }
      }
      for (final row in rows) {
        if (state.pages.containsKey(row.id)) continue;
        final page = row.savedPage(prefs, repo);
        if (page == null || page < 0) continue;
        state.pages[row.id] = page;
        // Old per-file preferences carry no timestamp. Prefer the chapter
        // named in the edition checkpoint, then the last started download.
        if (latest < 0) {
          last = row;
          if (source != null) {
            final key = source.checkpointKey;
            final saved = prefs.getStringList(
              repo?.checkpointKey(prefs, key) ?? key,
            );
            if (saved?.firstOrNull == row.sourceChapter) latest = 0;
          }
        }
      }
    }
    if (last != null) {
      final chapters = OfflineChapters(downloads, last);
      var i = chapters.rows.indexOf(last);
      while (state.done.contains(chapters.rows[i].id)) {
        if (!chapters.adjacent(i, 1)) return state;
        i++;
      }
      state.resume = chapters.rows[i].id;
    }
    return state;
  }
}

final offlineReadingProvider = FutureProvider.autoDispose
    .family<OfflineReading, (String, String)>((ref, key) {
      final policy = ref.watch(metadataContentPolicyProvider);
      List<DownloadedEpisode> eligible(List<DownloadedEpisode> all) => all
          .where(
            (e) =>
                e.kind == DownloadKind.manga &&
                e.isComplete &&
                e.mediaId == key.$1 &&
                e.addonId == key.$2 &&
                policy.allowsRecordedSource(e.media),
          )
          .toList();
      // A batch writes progress on every page. Reload reading positions only
      // when the set of usable downloads for this title actually changes.
      final rows = eligible(ref.read(downloadsProvider));
      ref.listen(downloadsProvider, (_, next) {
        if (!listEquals(rows, eligible(next))) ref.invalidateSelf();
      });
      return OfflineReading.load(rows, ref.watch(readerRepositoryProvider));
    });
