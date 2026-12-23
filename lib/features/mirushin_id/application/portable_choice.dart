import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Names an addon, a title, a chapter or a stream without describing it. The
/// other device compares it with what it finds in its own addon.
String choiceHint(String value) => sha256
    .convert(utf8.encode('mirushin/choice/v1/$value'))
    .toString()
    .substring(0, 12);

/// The key of a choice next to the position with [resumeKey].
String choiceKey(String resumeKey) => 'c${resumeKey.substring(1)}';

/// What a title was last watched or read with, in the form the server accepts.
///
/// The server refuses anything else: see `valid_choices` in the migrations.
class PortableChoice {
  const PortableChoice({
    required this.minute,
    required this.addon,
    this.season = 1,
    this.number = 0,
    this.percent = 0,
    this.title = '',
    this.entry = '',
    this.stream = '',
    this.quality = '',
    this.voiceover = '',
  });

  /// The server keeps this many titles and drops the oldest.
  static const limit = 40;

  static final _pattern = RegExp(
    r'^([0-9]{8})/([0-9]{1,4})/([0-9]{1,7}(?:\.[0-9]{1,4})?)/([0-9]{1,2}|100)/'
    r'([0-9a-f]{12})/([0-9a-f]{12})?/([0-9a-f]{12})?/([0-9a-f]{12})?/'
    r'(auto|[0-9]{3,4}p)?/([^\x00-\x1f\x7f]{0,40})$',
    unicode: true,
  );
  static final _quality = RegExp(r'^(auto|[0-9]{3,4}p)$');

  /// Minutes since 1970, for telling which of two devices was used later.
  final int minute;
  final int season;
  final double number;

  /// How much of the episode or chapter is behind.
  final int percent;

  /// The [choiceHint] of each, empty when it is not known.
  final String addon;
  final String title;
  final String entry;
  final String stream;

  final String quality;
  final String voiceover;

  static int minuteOf(DateTime time) => time.millisecondsSinceEpoch ~/ 60000;

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(minute * 60000);

  /// Null when the server would refuse it.
  String? get value {
    final part = number.toString().replaceFirst(RegExp(r'\.0$'), '');
    final text = [
      minute,
      season,
      part,
      percent.clamp(0, 100),
      addon,
      title,
      entry,
      stream,
      _quality.hasMatch(quality) ? quality : '',
      _label(voiceover),
    ].join('/');
    return _pattern.hasMatch(text) ? text : null;
  }

  /// A name too long to send is left out. Half a name matches nothing.
  static String _label(String text) {
    final label = text.trim();
    return label.runes.length <= 40 &&
            utf8.encode(label).length <= 96 &&
            !label.contains('://') &&
            !label.contains(RegExp(r'[\x00-\x1f\x7f]'))
        ? label
        : '';
  }

  static PortableChoice? parse(Object? value) {
    final match = value is String ? _pattern.firstMatch(value) : null;
    if (match == null) return null;
    return PortableChoice(
      minute: int.parse(match[1]!),
      season: int.parse(match[2]!),
      number: double.parse(match[3]!),
      percent: int.parse(match[4]!),
      addon: match[5]!,
      title: match[6] ?? '',
      entry: match[7] ?? '',
      stream: match[8] ?? '',
      quality: match[9] ?? '',
      voiceover: match[10]!,
    );
  }

  PortableChoice at({required int minute, required int percent}) =>
      PortableChoice(
        minute: minute,
        season: season,
        number: number,
        percent: percent,
        addon: addon,
        title: title,
        entry: entry,
        stream: stream,
        quality: quality,
        voiceover: voiceover,
      );

  /// Whether both name the same episode or chapter with the same settings. The
  /// time and the place in it may differ.
  bool sameAs(PortableChoice? other) =>
      other != null &&
      at(minute: 0, percent: 0)._parts ==
          other.at(minute: 0, percent: 0)._parts;

  Object get _parts => (
    season,
    number,
    addon,
    title,
    entry,
    stream,
    _quality.hasMatch(quality) ? quality : '',
    _label(voiceover),
  );
}

/// The place in an episode or chapter that a position was saved at.
typedef PortablePlace = ({int season, double number, double progress});
