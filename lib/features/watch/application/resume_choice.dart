import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/models/media_item.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../addons/protocol/addon_media.dart';
import '../../addons/protocol/addon_urls.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/portable_choice.dart';
import '../../mirushin_id/application/portable_journal.dart';
import '../../player/domain/player_models.dart';
import '../../reader/reader_repository.dart';
import '../domain/normalized_models.dart';

String resumeEntryKey(String value) =>
    sha256.convert(utf8.encode(value)).toString().substring(0, 24);

/// What another device knows only as a [choiceHint]. Each part is empty once it
/// has been found on this one.
typedef ResumeHint = ({String addon, String title, String stream});

String legacyAddonHint(String id) => choiceHint('legacy/$id');
String networkAddonHint(String key) => choiceHint('network/$key');

/// What a title was last watched or read with.
///
/// It names an addon installed on this device, so it stays on this device.
/// Links to streams and pages expire and are never part of it. Other devices
/// of a MiruShin ID get a [PortableChoice] instead.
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
    this.saved = 0,
    this.legacy = false,
    this.hint,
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

  /// [PortableChoice.minute] of the last change.
  final int saved;

  /// Whether [addon] is a Legacy JS addon although [match] is not known yet.
  final bool legacy;
  final ResumeHint? hint;

  bool get isLegacy => legacy || match != null;

  /// Whether the title still has to be looked up in the addon.
  bool get titleMissing =>
      match == null && title == null && (hint?.title.isNotEmpty ?? false);

  String get sourceTitle => match?.title ?? title?.title ?? '';

  bool get chapterFinished => read >= 1;

  /// Whether [bundle] has the remembered stream and voiceover selected, or
  /// has nothing else to choose from.
  bool matches(NormalizedStreamBundle bundle) =>
      (bundle.availableServers.length <= 1 ||
          isStream(bundle.selectedServer.title)) &&
      (bundle.availableVoiceOvers.length <= 1 ||
          _same(bundle.selectedVoiceOver?.label ?? '', voiceover));

  /// Whether a Legacy JS server called [name] is the remembered one.
  bool isStream(String name) => stream.isEmpty && hint != null
      ? hint!.stream == _streamHint(name, legacy: true)
      : _same(name, stream);

  /// Whether [key] is the remembered episode or chapter. Another device sends
  /// only the start of it.
  bool isEntry(String key) => entry.isNotEmpty && key.startsWith(entry);

  static bool _same(String left, String right) =>
      left.trim().toLowerCase() == right.trim().toLowerCase();

  ResumeChoice copyWith({
    String? addon,
    String? addonName,
    LegacyJsSearchResult? match,
    AddonMedia? title,
    bool? extended,
    String? label,
    double? read,
    String? next,
    String? stream,
    String? voiceover,
    String? quality,
    int? saved,
    bool? legacy,
  }) => ResumeChoice(
    addon: addon ?? this.addon,
    addonName: addonName ?? this.addonName,
    match: match ?? this.match,
    title: title ?? this.title,
    extended: extended ?? this.extended,
    progressId: progressId,
    season: season,
    number: number,
    entry: entry,
    label: label ?? this.label,
    page: page,
    pages: pages,
    read: read ?? this.read,
    text: text,
    next: next ?? this.next,
    stream: stream ?? this.stream,
    voiceover: voiceover ?? this.voiceover,
    quality: quality ?? this.quality,
    saved: saved ?? this.saved,
    legacy: legacy ?? this.legacy,
    hint: hint,
  );

  /// What the other devices may know of it.
  PortableChoice get portable {
    final href = match?.href ?? title?.id ?? '';
    return PortableChoice(
      minute: saved,
      addon: isLegacy ? legacyAddonHint(addon) : networkAddonHint(addon),
      title: href.isEmpty ? hint?.title ?? '' : choiceHint(href),
      season: season,
      number: number,
      percent: (read.clamp(0, 1) * 100).floor(),
      entry: entry.length > 12 ? entry.substring(0, 12) : entry,
      stream: stream.isEmpty
          ? hint?.stream ?? ''
          : _streamHint(stream, legacy: isLegacy),
      quality: quality,
      voiceover: voiceover,
    );
  }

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
      if (saved > 0) 'saved': saved,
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
        saved: count(data['saved']),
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
  required String Function(num number) label,
}) {
  final part = choice.number;
  if (choice.hint != null && part > 0 && choice.label.isEmpty) {
    // Names of chapters stay on the device that read them.
    final next = part.floor() + 1;
    choice = choice.copyWith(
      label: label(part == part.roundToDouble() ? part.round() : part),
      next: last != null && last > 0 && next > last ? '' : label(next),
    );
  }
  if (part > 0 && trackerProgress > part) {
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
            legacy: choice.legacy,
            hint: choice.hint,
          );
  }
  return choice.chapterFinished && choice.next.isEmpty ? null : choice;
}

/// The saved choice together with the episode it should open now.
class ResumeOffer {
  const ResumeOffer(
    this.choice, {
    required this.number,
    this.progress,
    this.estimated = false,
  });

  final ResumeChoice choice;
  final double number;
  final EpisodeProgress? progress;

  /// Another device sends its place in the episode, but not the exact length.
  final bool estimated;

  /// Empty when the offer moves on to another episode.
  String get entry => number == choice.number ? choice.entry : '';
}

/// The stream of [servers] that matches the remembered one. Names of the same
/// release differ between episodes only in numbers: the episode itself, the
/// size, the seeds. Null when the choice is not obvious.
MediaServer? resumedServer(List<MediaServer> servers, ResumeChoice choice) {
  if (servers.length == 1) return servers.single;
  final stream = choice.stream;
  final exact = servers.where((server) => server.name == stream);
  if (exact.length == 1) return exact.single;
  final hint = stream.isEmpty ? choice.hint?.stream : null;
  final alike = servers.where(
    (server) => hint != null && hint.isNotEmpty
        ? _streamHint(server.name, legacy: false) == hint
        : _streamShape(server.name) == _streamShape(stream),
  );
  return alike.length == 1 ? alike.single : null;
}

/// The stream of another episode that looks most like the one named [last].
MediaServer? similarServer(List<MediaServer> servers, String? last) =>
    servers.where((server) => server.name == last).firstOrNull ??
    servers
        .where(
          (server) =>
              last != null && _streamShape(server.name) == _streamShape(last),
        )
        .firstOrNull;

String _streamShape(String name) => name.toLowerCase().replaceAllMapped(
  RegExp(r'\d{3,4}p|\d+'),
  (match) => match[0]!.endsWith('p') ? match[0]! : '#',
);

// Legacy JS servers of one title keep their names and may differ in a number.
String _streamHint(String name, {required bool legacy}) => choiceHint(
  'stream/${legacy ? name.trim().toLowerCase() : _streamShape(name)}',
);

/// The later one of what this device and the account remember.
///
/// Whatever both agree on keeps its full record: this device knows the title,
/// the other one only sent its hash.
ResumeChoice? latestChoice(ResumeChoice? local, PortableChoice? cloud) {
  if (cloud == null || (local != null && local.saved >= cloud.minute)) {
    return local;
  }
  final own = local?.portable;
  final sameAddon = own?.addon == cloud.addon;
  final sameTitle = sameAddon && own!.title == cloud.title;
  final sameEntry =
      sameTitle &&
      own.season == cloud.season &&
      own.number == cloud.number &&
      own.entry == cloud.entry;
  final sameStream = sameAddon && own!.stream == cloud.stream;
  return ResumeChoice(
    addon: sameAddon ? local!.addon : '',
    addonName: sameAddon ? local!.addonName : '',
    legacy: sameAddon && local!.isLegacy,
    match: sameTitle ? local!.match : null,
    title: sameTitle ? local!.title : null,
    extended: sameTitle && local!.extended,
    progressId: sameTitle ? local!.progressId : '',
    season: cloud.season,
    number: cloud.number,
    entry: sameEntry ? local!.entry : cloud.entry,
    label: sameEntry ? local!.label : '',
    next: sameEntry ? local!.next : '',
    read: cloud.percent / 100,
    // Pages are counted differently by each reader. A share is not.
    text: true,
    stream: sameStream ? local!.stream : '',
    voiceover: cloud.voiceover,
    quality: cloud.quality,
    saved: cloud.minute,
    hint: (
      addon: sameAddon ? '' : cloud.addon,
      title: sameTitle ? '' : cloud.title,
      stream: sameStream ? '' : cloud.stream,
    ),
  );
}

final resumeChoicesProvider = Provider<ResumeChoices>((ref) {
  final choices = ResumeChoices(
    ref.watch(readerOwnerProvider),
    account: ref.watch(mirushinIdProvider),
  );
  ref.onDispose(choices.dispose);
  return choices;
});

typedef ResumeTitle = ({MediaType type, String id, String? key});

ResumeTitle resumeTitle(MediaItem item) =>
    (type: item.type, id: item.id, key: resumeKey(item.type, item.externalIds));

/// Follows the choice of one title.
final resumeChoiceProvider = StreamProvider.autoDispose
    .family<ResumeChoice?, ResumeTitle>((ref, title) async* {
      final choices = ref.watch(resumeChoicesProvider);
      yield await choices.latest(title);
      await for (final (type, id, key) in choices._changes.stream) {
        if ((type == title.type && id == title.id) ||
            (key != null && key == title.key)) {
          yield await choices.latest(title);
        }
      }
    });

/// The last choice for each title of one profile, newest first.
class ResumeChoices {
  ResumeChoices(this.owner, {this.account}) : _user = account?.user?.id {
    account?.addListener(_accountChanged);
  }

  final String owner;
  final MirushinIdController? account;
  final String? _user;
  final _changes = StreamController<(MediaType?, String?, String?)>.broadcast();
  Map<String, String?> _cloud = const {};

  void dispose() {
    account?.removeListener(_accountChanged);
    unawaited(_changes.close());
  }

  /// A reader can report its last page after the account was changed.
  MirushinIdController? get _account =>
      account?.user?.id == _user ? account : null;

  void _accountChanged() {
    if (_changes.isClosed || !_changes.hasListener) return;
    final cloud = {
      for (final MapEntry(:key, :value)
          in (_account?.choices ?? const <String, PortableChoice>{}).entries)
        key: value.value,
    };
    final before = _cloud;
    _cloud = cloud;
    for (final key in {...before.keys, ...cloud.keys}) {
      if (before[key] != cloud[key]) _changes.add((null, null, key));
    }
  }

  /// The choice made last on any device of the account.
  Future<ResumeChoice?> latest(ResumeTitle title) async => latestChoice(
    await read(title.type, title.id),
    _account?.choice(title.key),
  );

  /// Recent choices from this profile only. Resolve portable choices against
  /// the current library without storing URLs or copying another user's data.
  Future<Map<String, ResumeChoice>> recent(Iterable<MediaItem> library) async {
    final stored = _parse(await SharedPreferences.getInstance());
    final result = {
      for (final row in stored.entries)
        row.key.substring(row.key.indexOf(':') + 1): row.value,
    };
    final cloud = _account?.choices;
    if (cloud != null && cloud.isNotEmpty) {
      for (final item in library) {
        final key = resumeTitle(item).key;
        if (key == null || !cloud.containsKey(key)) continue;
        final merged = latestChoice(result[item.id], cloud[key]);
        if (merged != null) result[item.id] = merged;
      }
    }
    // Stable for multiple choices in the same minute (storage is newest first).
    final ids = result.keys.toList();
    final order = {for (final e in ids.indexed) e.$2: e.$1};
    ids.sort((a, b) {
      final time = result[b]!.saved.compareTo(result[a]!.saved);
      return time != 0 ? time : order[a]!.compareTo(order[b]!);
    });
    return {for (final id in ids.take(_limit)) id: result[id]!};
  }

  Stream<void> get changes => _changes.stream.map((_) {});

  /// The title used last on this device.
  Future<({String id, int saved})?> newestHere() async {
    final preferences = await SharedPreferences.getInstance();
    final newest = _parse(preferences).entries.firstOrNull;
    return newest == null
        ? null
        : (
            id: newest.key.substring(newest.key.indexOf(':') + 1),
            saved: newest.value.saved,
          );
  }

  /// The [resumeKey] of the title used last on any device of the account.
  ({String key, int saved})? get newestInAccount {
    ({String key, int saved})? newest;
    for (final MapEntry(:key, value: choice)
        in (_account?.choices ?? const <String, PortableChoice>{}).entries) {
      if (newest == null || choice.minute > newest.saved) {
        newest = (key: key, saved: choice.minute);
      }
    }
    return newest;
  }

  /// The position of a title in the account.
  ResumePoint? point(String? key) => _account?.resumePoint(key);

  /// Adds where another device stopped, unless this one was used later.
  Map<(int, double), EpisodeProgress> withAccount(
    Map<(int, double), EpisodeProgress> checkpoints,
    String? key,
  ) {
    final choice = _account?.choice(key);
    if (choice == null || choice.percent == 0) return checkpoints;
    final place = (choice.season, choice.number);
    final own = checkpoints[place];
    if (own != null && !own.updatedAt.isBefore(choice.time)) return checkpoints;
    final point = this.point(key);
    final seconds =
        point != null &&
            point.season == choice.season &&
            point.part == choice.number
        ? point.offset
        : 0;
    final watched = choice.percent >= 85;
    if (!watched && seconds == 0) return checkpoints;
    return {
      ...checkpoints,
      place: EpisodeProgress(
        positionSeconds: seconds,
        durationSeconds: seconds == 0 ? null : seconds * 100 ~/ choice.percent,
        updatedAt: choice.time,
        completed: watched,
      ),
    };
  }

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

  /// With the [ids] of the title it also reaches the other devices.
  Future<void> save(
    MediaType type,
    String mediaId,
    ResumeChoice choice, {
    Map<String, String> ids = const {},
  }) async {
    if (mediaId.trim().isEmpty) return;
    choice = choice.copyWith(saved: PortableChoice.minuteOf(clock.now()));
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
    await _account?.recordChoice(resumeKey(type, ids), choice.portable);
    if (!_changes.isClosed) _changes.add((type, mediaId, null));
  }

  /// Keeps up with a stream or a quality changed inside the player.
  Future<void> updateStream(
    MediaType type,
    String mediaId, {
    required String source,
    required String stream,
    required String voiceover,
    required String quality,
    Map<String, String> ids = const {},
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
      choice.copyWith(stream: stream, voiceover: voiceover, quality: quality),
      ids: ids,
    );
  }
}
