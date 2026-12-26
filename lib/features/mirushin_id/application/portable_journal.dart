import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/models/media_item.dart';
import '../../player/domain/player_models.dart';
import 'portable_choice.dart';
import 'public_addon.dart';

typedef PortableDoc = Map<String, Object?>;

String? resumeKey(MediaType type, Map<String, String> ids) {
  final providers = (type == MediaType.manga || type == MediaType.anime)
      ? const ['mal', 'anilist', 'shikimori']
      : const ['tmdb'];
  for (final name in providers) {
    final id = ids[name];
    if (id != null && RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(id)) {
      return 'r.$name.${type.name}.$id';
    }
  }
  return null;
}

String? resumeSource(Object? value) {
  if (value is! String) return null;
  return RegExp(
    r'^[0-9]{1,4}/[0-9]{1,7}(?:\.[0-9]{1,4})?/[0-9]{1,7}@([0-9a-f]{16})$',
  ).firstMatch(value)?.group(1);
}

typedef ResumePoint = ({int season, double part, int offset});

ResumePoint? parseResume(Object? value) {
  if (value is String && resumeSource(value) != null) {
    value = value.split('@').first;
  }
  if (value is! String ||
      !RegExp(
        r'^[0-9]{1,4}/[0-9]{1,7}(\.[0-9]{1,4})?/[0-9]{1,7}$',
      ).hasMatch(value)) {
    return null;
  }
  final fields = value.split('/');
  return (
    season: int.parse(fields[0]),
    part: double.parse(fields[1]),
    offset: int.parse(fields[2]),
  );
}

// No manifest URLs (including path credentials), raw responses or executable
// material leave the device. The destination must supply and approve a URL.
PortableDoc addonFingerprints(String? raw) {
  if (raw == null) return {};
  final decoded = jsonDecode(raw);
  if (decoded is! Map ||
      decoded['version'] != 1 ||
      decoded['addons'] is! List) {
    throw const FormatException();
  }
  final safe = <String, Object?>{};
  for (final item in decoded['addons'] as List) {
    if (item is! Map ||
        item['manifest'] is! Map ||
        item['allowLocal'] == true) {
      continue;
    }
    final key = addonHintKey(
      item['manifest']['id'],
      extended: item['capabilities'] != null,
    );
    if (key == null) continue;
    safe.putIfAbsent(
      key,
      () => safe.length * 2 + (item['enabled'] == true ? 1 : 0),
    );
    if (safe.length == 12) break;
  }
  return safe;
}

const readerDirectionKey = 'addons.reader.direction.v1';
const portablePlayerKey = 'mirushin.player.settings';
const extendedPlayerFields = {
  'showSkipOpeningButton',
  'showSkipEndingButton',
  'showNextEpisodeButton',
  'seekPreviewsEnabled',
  'seekPreviewMode',
};
const mediaFields = {
  'playbackSpeed',
  'seekInterval',
  'subtitlesEnabled',
  'subtitleFontSize',
  'subtitleTextColor',
  'subtitleHasBackground',
  'subtitleBackgroundOpacity',
  'autoSkipOpening',
  'autoSkipEnding',
  'autoplayNext',
  'useAniSkip',
  'showSkipButtons',
};
PortableDoc readPortableMedia(
  SharedPreferences prefs,
  String? language, {
  bool extended = false,
}) {
  final raw = prefs.getString(portablePlayerKey);
  final settings = raw == null
      ? const PlayerSettings()
      : PlayerSettings.fromJson(
          Map<String, Object?>.from(jsonDecode(raw) as Map),
        );
  final direction = prefs.getString(readerDirectionKey);
  return {
    'language': const {'en', 'ru', 'ja'}.contains(language)
        ? language
        : 'system',
    'reader': const {'leftToRight', 'rightToLeft'}.contains(direction)
        ? direction
        : 'source',
    ...portablePlayerSettings(settings, extended: extended),
  };
}

PortableDoc portablePlayerSettings(
  PlayerSettings settings, {
  required bool extended,
}) {
  final values = settings.toJson();
  return {
    for (final key in mediaFields) key: values[key],
    if (extended)
      for (final key in extendedPlayerFields) key: values[key],
    if (RegExp(
      r'^(auto|[0-9]{3,4}p)$',
    ).hasMatch('${values["preferredQuality"]}'))
      'preferredQuality': values['preferredQuality'],
    for (final key in ['preferredVoiceover', 'preferredSubtitleLanguage'])
      if (const {
        '',
        'ru',
        'en',
        'ja',
        'Russian',
        'English',
        'Japanese',
        'Русский',
        'Английский',
        'Японский',
        '日本語',
      }.contains(values[key]))
        key: values[key],
  };
}

/// Per-owner durable outbox. Only the server revision orders writes.
/// A missing key relative to the accepted baseline is a deletion.
class PortableJournal {
  PortableJournal(this.prefs, this.owner);
  static const resumeLimit = 100;
  static const legacyLimit = 16;
  bool _expanded = false;
  bool get expanded => _expanded;
  void useServerVersion(Object? version) {
    if (version == 2) {
      _expanded = true;
    } else if (_expanded) {
      // Never shrink an offline v2 outbox following a server rollback.
      throw StateError('This journal requires portable sync version 2.');
    }
  }

  // Oldest first. Explicit lists survive JSON map reordering on both sides.
  List<String> _recent = [];
  List<String> _activity = [];
  List<String> activityFor(PortableDoc patch) =>
      _activity.where((key) => patch[key] != null).toList();

  static List<String> _order(PortableDoc doc, Object? order) {
    final keys = doc.keys
        .where((k) => k.startsWith('r.') && doc[k] != null)
        .toSet();
    if (order == null) return keys.toList()..sort();
    final list = List<String>.from(order as List);
    if (list.length != keys.length || !list.toSet().containsAll(keys)) {
      throw const FormatException('Invalid resume order');
    }
    return list;
  }

  List<String> get _orderedKeys => [
    for (final key in _recent)
      if (!_pending.containsKey(key)) key,
    ..._activity,
  ];
  final SharedPreferences prefs;
  final String owner;
  String get _key =>
      'mirushinId.portable.v1.${sha256.convert(utf8.encode(owner))}';
  bool get enabled => prefs.containsKey(_key);
  PortableDoc _remote = {};
  PortableDoc _pending = {};
  PortableDoc _seen = {};
  int revision = 0;
  bool conflict = false;
  bool get dirty => _pending.isNotEmpty;
  PortableDoc get view {
    final doc = {..._remote, ..._pending}..removeWhere((k, v) => v == null);
    if (_expanded) {
      final order = _orderedKeys;
      for (var i = 0; i < order.length - resumeLimit; i++) {
        doc.remove(order[i]);
      }
    }
    return doc;
  }

  List<PublicAddon> get publicAddons => [
    for (final entry in view.entries)
      ?PublicAddon.decode(entry.key, entry.value),
  ]..sort((a, b) => a.rank.compareTo(b.rank));

  Future<void> savePublicAddon(PublicAddon item, {required bool remove}) async {
    if (!_expanded || !enabled) throw StateError('Portable sync unavailable');
    if (!remove &&
        !view.containsKey(item.key) &&
        publicAddons.length >= PublicAddon.limit) {
      throw StateError('Public addon limit reached');
    }
    _pending[item.key] = remove ? null : item.value;
    await persist();
  }

  List<AddonHint> get unmatchedHints => [
    for (final entry in view.entries)
      if (!_seen.containsKey(entry.key))
        ?decodeAddonHint(entry.key, entry.value),
  ];
  int get missingAddons => view.keys
      .where((k) => k.startsWith('a.') && !_seen.containsKey(k))
      .length;
  ResumePoint? resume(String? key) =>
      key == null ? null : parseResume(view[key]);
  void restore() {
    final raw = prefs.getString(_key);
    if (raw == null) return;
    final s = jsonDecode(raw) as Map;
    _remote = Map.from(s['remote']);
    _pending = Map.from(s['pending']);
    _seen = Map.from(s['seen']);
    // Older builds tracked the decoder. Ignore old edits without sending a
    // deletion to devices that still use the old version.
    _seen.remove('playerBackend');
    _pending.remove('playerBackend');
    if (_pending['subtitleBackgroundOpacity'] case final num opacity) {
      _pending['subtitleBackgroundOpacity'] =
          PlayerSettings.normalizeSubtitleOpacity(opacity.toDouble());
    }
    _expanded = s['version'] == 2;
    _recent = _order(_remote, s['recent']);
    _activity = _order(_pending, s['activity']);
    revision = s['revision'] as int;
  }

  Future<void> persist() async {
    final ok = await prefs.setString(
      _key,
      jsonEncode({
        'remote': _remote,
        'pending': _pending,
        'seen': _seen,
        'revision': revision,
        'version': _expanded ? 2 : 1,
        'recent': _recent,
        'activity': _activity,
      }),
    );
    if (!ok) throw StateError('Portable changes were not saved.');
  }

  Future<void> disable() async {
    await prefs.remove(_key);
  }

  static final _resumeKey = RegExp(
    r'^r\.(mal|anilist|shikimori|tmdb)\.(anime|movie|series|manga)\.[1-9][0-9]{0,9}$',
  );

  PortableChoice? choice(String? key) =>
      key == null ? null : PortableChoice.parse(view[choiceKey(key)]);

  /// Titles with a choice, by the key of their position.
  Map<String, PortableChoice> get choices => {
    for (final entry in view.entries)
      if (entry.key.startsWith('c.'))
        'r${entry.key.substring(1)}': ?PortableChoice.parse(entry.value),
  };

  /// Null removes it. True when the server should hear about it soon: a moved
  /// place alone can wait for the next write.
  Future<bool> saveChoice(String? key, PortableChoice? choice) async {
    if (key == null || !enabled || !_expanded || !_resumeKey.hasMatch(key)) {
      return false;
    }
    final before = this.choice(key);
    if (choice != null &&
        before != null &&
        choice.percent == 0 &&
        before.percent < 100 &&
        !key.contains('.manga.') &&
        choice.season == before.season &&
        choice.number == before.number) {
      // Opening an episode again does not lose the place in it.
      choice = choice.at(minute: choice.minute, percent: before.percent);
    }
    final value = choice?.value;
    if (value == before?.value || (choice != null && value == null)) {
      return false;
    }
    _setChoice(choiceKey(key), value);
    await persist();
    return choice == null ||
        !choice.sameAs(before) ||
        (choice.percent == 100) != (before!.percent == 100);
  }

  void _setChoice(String key, String? value) {
    _pending[key] = value;
    if (value == null && !_remote.containsKey(key)) _pending.remove(key);
    final unsent = [
      for (final entry in _pending.entries)
        if (entry.key.startsWith('c.') && entry.value != null) entry,
    ]..sort((a, b) => '${b.value}'.compareTo('${a.value}'));
    for (final old in unsent.skip(PortableChoice.limit)) {
      _pending.remove(old.key);
    }
  }

  /// [place] keeps the choice of the title in step with its position.
  Future<bool> checkpoint(
    String? key,
    ResumePoint? point, {
    String? sourceHint,
    PortablePlace? place,
  }) async {
    if (key == null || !enabled || !_resumeKey.hasMatch(key)) return false;
    final suffix =
        _expanded &&
            sourceHint != null &&
            RegExp(r'^[0-9a-f]{16}$').hasMatch(sourceHint)
        ? '@$sourceHint'
        : '';
    final text = point == null
        ? null
        : '${point.season}/${point.part.toString().replaceFirst(RegExp(r"\.0$"), "")}/${point.offset}$suffix';
    if (text != null && parseResume(text) == null) return false;
    final choice = place == null ? null : this.choice(key);
    final moved =
        choice != null &&
            choice.season == place!.season &&
            choice.number == place.number
        ? choice
              .at(
                minute: PortableChoice.minuteOf(clock.now()),
                percent: (place.progress.clamp(0, 1) * 100).floor(),
              )
              .value
        : null;
    if (moved != null) _setChoice(choiceKey(key), moved);
    if (view[key] == text) {
      if (moved != null) await persist();
      return moved != null && place!.progress >= 1 && choice!.percent < 100;
    }
    _pending.remove(key);
    _pending[key] = text;
    _activity.remove(key);
    if (text != null) _activity.add(key);
    // In v2 let the server choose any remote victim using the latest
    // accepted chronology. Only cap unsent local points while offline.
    final keys = _expanded ? _activity : _orderedKeys;
    if (keys.length > (_expanded ? resumeLimit : legacyLimit)) {
      final remove = keys.first;
      _activity.remove(remove);
      if (_remote.containsKey(remove)) {
        _pending[remove] = null;
      } else {
        _pending.remove(remove);
      }
    }
    _pending.removeWhere((k, v) => v == null && !_remote.containsKey(k));
    await persist();
    return true;
  }

  // Separate local and remote baselines so an unavailable addon is never
  // mistaken for an intentional removal on a second device.
  void capture(PortableDoc current) {
    for (final key in {..._seen.keys, ...current.keys}) {
      // Fields introduced by a protocol upgrade have no local edit history.
      // Do not turn this device's default into a write over an existing value.
      if (revision > 0 &&
          !_seen.containsKey(key) &&
          _remote.containsKey(key) &&
          (extendedPlayerFields.contains(key) ||
              const {
                'titleLanguage',
                'libraryPage',
                'metadataLanguage',
              }.contains(key))) {
        continue;
      }
      if (current[key] != _seen[key] && (_seen.isNotEmpty || revision == 0)) {
        _pending[key] = current[key];
      }
    }
    _seen = Map.of(current);
  }

  PortableDoc changes(PortableDoc server, int rev) {
    if (rev < revision) throw StateError('Cloud revision moved backwards.');
    final patch = <String, Object?>{};
    conflict = false;
    for (final e in _pending.entries) {
      if (server[e.key] == e.value) continue;
      if (e.key.startsWith('c.')) {
        // Both devices were right in turn. The later choice stands.
        final other = PortableChoice.parse(server[e.key]);
        final mine = PortableChoice.parse(e.value);
        if (rev == revision ||
            other == null ||
            mine == null ||
            mine.minute >= other.minute) {
          patch[e.key] = e.value;
        }
        continue;
      }
      if (rev != revision && server[e.key] != _remote[e.key]) {
        // On first enable the preferences are a seed for an empty account.
        // Adopting an existing account's values is a normal first download.
        if (revision != 0 || !_seen.containsKey(e.key)) conflict = true;
        continue;
      }
      patch[e.key] = e.value;
    }
    // A second device may have filled the last slot while offline. Keep
    // committed references and allow unrelated settings to sync.
    final projectedRefs = {...server, ...patch}
      ..removeWhere((k, v) => v == null || !k.startsWith('p.'));
    if (projectedRefs.length > PublicAddon.limit) {
      for (final key in patch.keys.toList().reversed) {
        if (!key.startsWith('p.') ||
            server.containsKey(key) ||
            patch[key] == null) {
          continue;
        }
        patch.remove(key);
        projectedRefs.remove(key);
        conflict = true;
        if (projectedRefs.length <= PublicAddon.limit) break;
      }
    }
    for (final group in {if (!_expanded) 'r.': legacyLimit, 'a.': 12}.entries) {
      final projected = {...server, ...patch}
        ..removeWhere((k, v) => v == null || !k.startsWith(group.key));
      while (projected.length > group.value) {
        final victim = projected.keys.firstWhere(
          (k) => !patch.containsKey(k),
          orElse: () => projected.keys.first,
        );
        projected.remove(victim);
        patch[victim] = null;
      }
    }
    return patch;
  }

  PortableDoc get pending => Map.of(_pending);
  Future<void> accept(
    PortableDoc doc,
    int rev,
    PortableDoc sent,
    PortableDoc applied, {
    Object? recent,
  }) async {
    final order = _order(doc, recent);
    if (_expanded && (recent == null || order.length > resumeLimit)) {
      throw const FormatException('Missing or oversized server resume order');
    }
    _recent = order;
    // A reset during the first upload may have coalesced away its local
    // insertion before the server acknowledged it. Preserve that reset.
    for (final key in sent.keys) {
      if ((key.startsWith('r.') || key.startsWith('c.')) &&
          sent[key] != null &&
          !_pending.containsKey(key) &&
          doc[key] == sent[key] &&
          !_remote.containsKey(key)) {
        _pending[key] = null;
      }
    }
    _remote = Map.of(doc);
    revision = rev;
    _seen = Map.of(applied);
    _pending.removeWhere((k, v) => sent.containsKey(k) && sent[k] == v);
    _activity.removeWhere((key) => _pending[key] == null);
    if (enabled) await persist();
  }
}
