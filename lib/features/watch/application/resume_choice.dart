import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/models/media_item.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../addons/protocol/addon_media.dart';
import '../../addons/protocol/addon_urls.dart';
import '../../player/domain/player_models.dart';
import '../../reader/reader_repository.dart';
import '../domain/normalized_models.dart';

String resumeEntryKey(String value) =>
    sha256.convert(utf8.encode(value)).toString().substring(0, 24);

/// What a title was last watched or read with.
///
/// It names an addon installed on this device, so it stays on this device.
/// Links to streams and pages expire and are never part of it.
class ResumeChoice {
  const ResumeChoice({
    required this.addon,
    required this.addonName,
    this.match,
    this.title,
    this.extended = false,
    this.progressId = '',
    this.season = 1,
    this.number = 0,
    this.entry = '',
    this.label = '',
    this.page = 0,
    this.pages = 0,
    this.read = 0,
    this.text = false,
    this.next = '',
    this.stream = '',
    this.voiceover = '',
    this.quality = '',
  });

  /// Installed addon id or key.
  final String addon;
  final String addonName;

  /// The Legacy JS search result that was picked.
  final LegacyJsSearchResult? match;

  /// The catalog title of a network addon that was picked by hand. A network
  /// addon without it finds episodes by the ids of the library title.
  final AddonMedia? title;
  final bool extended;

  /// Playback progress is kept under this id when it differs from the title.
  final String progressId;
  final int season;
  final double number;

  /// [resumeEntryKey] of the episode or chapter.
  final String entry;

  /// Chapter name, its page and page count.
  final String label;
  final int page;
  final int pages;

  /// How much of the chapter is behind, 1 at its very end.
  final double read;

  /// A chapter of text has no pages to count.
  final bool text;
  final String next;

  final String stream;
  final String voiceover;
  final String quality;

  String get sourceTitle => match?.title ?? title?.title ?? '';

  bool get chapterFinished => read >= 1;

  /// Whether [bundle] has the remembered stream and voiceover selected, or
  /// has nothing else to choose from.
  bool matches(NormalizedStreamBundle bundle) =>
      (bundle.availableServers.length <= 1 ||
          _same(bundle.selectedServer.title, stream)) &&
      (bundle.availableVoiceOvers.length <= 1 ||
          _same(bundle.selectedVoiceOver?.label ?? '', voiceover));

  static bool _same(String left, String right) =>
      left.trim().toLowerCase() == right.trim().toLowerCase();

  ResumeChoice withStream({
    required String stream,
    required String voiceover,
    required String quality,
  }) => ResumeChoice(
    addon: addon,
    addonName: addonName,
    match: match,
    title: title,
    extended: extended,
    progressId: progressId,
    season: season,
    number: number,
    entry: entry,
    label: label,
    page: page,
    pages: pages,
    read: read,
    text: text,
    next: next,
    stream: stream,
    voiceover: voiceover,
    quality: quality,
  );

  Map<String, Object?> toJson() {
    final match = this.match;
    final title = this.title;
    return {
      'addon': addon,
      'name': addonName,
      if (match != null)
        'match': {
          'title': match.title,
          'href': match.href,
          'language': match.languageCode,
          'query': match.query,
          'score': match.score,
          if (match.raw.isNotEmpty) 'raw': match.raw,
        },
      if (title != null)
        'title': {
          'id': title.id,
          'type': title.type,
          'name': title.title,
          'classification': title.rating.name,
          'readingDirection': title.direction,
          'externalIds': title.externalIds,
        },
      if (extended) 'extended': true,
      if (progressId.isNotEmpty) 'progress': progressId,
      'season': season,
      'number': number,
      'entry': entry,
      if (label.isNotEmpty) 'label': label,
      if (pages > 0) ...{'page': page, 'pages': pages, 'read': read},
      if (text) 'text': true,
      if (next.isNotEmpty) 'next': next,
      if (stream.isNotEmpty) 'stream': stream,
      if (voiceover.isNotEmpty) 'voiceover': voiceover,
      if (quality.isNotEmpty) 'quality': quality,
    };
  }

  /// Null for anything this version did not write.
  static ResumeChoice? parse(Object? data) {
    if (data is! Map) return null;
    String text(Object? value) => value is String ? value : '';
    int count(Object? value) => value is int && value > 0 ? value : 0;
    final addon = text(data['addon']);
    if (addon.isEmpty) return null;
    final match = data['match'];
    final title = data['title'];
    final extended = data['extended'] == true;
    try {
      return ResumeChoice(
        addon: addon,
        addonName: text(data['name']),
        match: match is Map && text(match['href']).isNotEmpty
            ? LegacyJsSearchResult(
                addonId: addon,
                addonName: text(data['name']),
                title: text(match['title']),
                image: '',
                href: text(match['href']),
                languageCode: text(match['language']),
                query: text(match['query']),
                score: match['score'] is num
                    ? (match['score'] as num).toDouble()
                    : 0,
                raw: match['raw'] is Map
                    ? Map<String, dynamic>.from(match['raw'] as Map)
                    : const {},
              )
            : null,
        title: title is Map
            ? AddonMedia(
                Map<String, dynamic>.from(title),
                expectedType: text(title['type']),
                extended: extended,
              )
            : null,
        extended: extended,
        progressId: text(data['progress']),
        season: data['season'] is int ? data['season'] as int : 1,
        number: data['number'] is num ? (data['number'] as num).toDouble() : 0,
        entry: text(data['entry']),
        label: text(data['label']),
        page: count(data['page']),
        pages: count(data['pages']),
        read: data['read'] is num
            ? (data['read'] as num).toDouble().clamp(0, 1)
            : 0,
        text: data['text'] == true,
        next: text(data['next']),
        stream: text(data['stream']),
        voiceover: text(data['voiceover']),
        quality: text(data['quality']),
      );
    } on AddonException {
      return null;
    }
  }
}

/// What reading goes on with, or null when nothing is left to read.
///
/// A tracker ahead of [choice] means that later chapters were read elsewhere.
/// The next one is then found by its number, so it has no entry.
ResumeChoice? resumeChapter(
  ResumeChoice choice, {
  required int trackerProgress,
  int? last,
  required String Function(int number) label,
}) {
  if (choice.number > 0 && trackerProgress > choice.number) {
    final number = trackerProgress + 1;
    return last != null && last > 0 && number > last
        ? null
        : ResumeChoice(
            addon: choice.addon,
            addonName: choice.addonName,
            match: choice.match,
            title: choice.title,
            extended: choice.extended,
            number: number.toDouble(),
            label: label(number),
          );
  }
  return choice.chapterFinished && choice.next.isEmpty ? null : choice;
}

/// The saved choice together with the episode it should open now.
class ResumeOffer {
  const ResumeOffer(this.choice, {required this.number, this.progress});

  final ResumeChoice choice;
  final double number;
  final EpisodeProgress? progress;

  /// Empty when the offer moves on to another episode.
  String get entry => number == choice.number ? choice.entry : '';
}

/// The stream of [servers] that matches the remembered one. Names of the same
/// release differ between episodes only in numbers: the episode itself, the
/// size, the seeds. Null when the choice is not obvious.
MediaServer? resumedServer(List<MediaServer> servers, String stream) {
  if (servers.length == 1) return servers.single;
  final exact = servers.where((server) => server.name == stream);
  if (exact.length == 1) return exact.single;
  String shape(String name) => name.toLowerCase().replaceAllMapped(
    RegExp(r'\d{3,4}p|\d+'),
    (match) => match[0]!.endsWith('p') ? match[0]! : '#',
  );
  final alike = servers.where((server) => shape(server.name) == shape(stream));
  return alike.length == 1 ? alike.single : null;
}

final resumeChoicesProvider = Provider<ResumeChoices>((ref) {
  final choices = ResumeChoices(ref.watch(readerOwnerProvider));
  ref.onDispose(choices._changes.close);
  return choices;
});

/// Follows the choice of one title.
final resumeChoiceProvider = StreamProvider.autoDispose
    .family<ResumeChoice?, (MediaType, String)>((ref, title) async* {
      final choices = ref.watch(resumeChoicesProvider);
      final (type, mediaId) = title;
      yield await choices.read(type, mediaId);
      await for (final changed in choices._changes.stream) {
        if (changed == title) yield await choices.read(type, mediaId);
      }
    });

/// The last choice for each title of one profile, newest first.
class ResumeChoices {
  ResumeChoices(this.owner);

  final String owner;
  final _changes = StreamController<(MediaType, String)>.broadcast();

  static const keyPrefix = 'resume.choices.v1.';
  static const _limit = 60;

  // Some modules pack a whole page into a link. The preferences file is read
  // at every start and must stay small.
  static const _maxLength = 6000;

  String get _key => '$keyPrefix$owner';

  static String _id(MediaType type, String mediaId) =>
      '${type.name}:${mediaId.trim()}';

  List<Object?> _entries(SharedPreferences preferences) {
    try {
      final data = jsonDecode(preferences.getString(_key) ?? '[]');
      return data is List ? data : const [];
    } on FormatException {
      return const [];
    }
  }

  Map<String, ResumeChoice> _parse(SharedPreferences preferences) => {
    for (final entry in _entries(preferences))
      if (entry is Map && entry['id'] is String)
        entry['id'] as String: ?ResumeChoice.parse(entry),
  };

  Future<ResumeChoice?> read(MediaType type, String mediaId) async =>
      _parse(await SharedPreferences.getInstance())[_id(type, mediaId)];

  Future<void> save(MediaType type, String mediaId, ResumeChoice choice) async {
    if (mediaId.trim().isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    final id = _id(type, mediaId);
    final entry = {'id': id, ...choice.toJson()};
    await preferences.setString(
      _key,
      jsonEncode(
        [
          if (jsonEncode(entry).length <= _maxLength) entry,
          for (final other in _entries(preferences))
            if (other is Map && other['id'] != id) other,
        ].take(_limit).toList(),
      ),
    );
    if (!_changes.isClosed) _changes.add((type, mediaId));
  }

  /// Keeps up with a stream or a quality changed inside the player.
  Future<void> updateStream(
    MediaType type,
    String mediaId, {
    required String source,
    required String stream,
    required String voiceover,
    required String quality,
  }) async {
    final choice = await read(type, mediaId);
    // The stream list of a network title can mix several addons.
    if (choice == null ||
        (choice.match == null && choice.addonName != source)) {
      return;
    }
    await save(
      type,
      mediaId,
      choice.withStream(stream: stream, voiceover: voiceover, quality: quality),
    );
  }
}
