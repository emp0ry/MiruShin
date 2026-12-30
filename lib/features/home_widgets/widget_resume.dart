import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../shared/models/media_item.dart';
import '../reader/reader_repository.dart';
import '../settings/application/settings_state.dart';
import 'widget_data.dart';
import 'widget_kind.dart';

/// A custom URL scheme is public. Only a link we published for this profile
/// may skip the confirmation on the watch/reader page.
class WidgetResumeAccess {
  WidgetResumeAccess(this._prefs);
  final SharedPreferences _prefs;
  static const _key = 'home_widgets.resume.v1';

  String _slot(String owner, String id) =>
      sha256.convert(utf8.encode('$owner/$id')).toString();

  bool allows(String owner, String id, String token) {
    if (token.isEmpty || token.contains('/')) return false;
    final link = '${_slot(owner, id)}/$token';
    // Existing installations have two-part entries without a cache key.
    return (_prefs.getStringList(_key) ?? const []).any(
      (entry) => entry == link || entry.startsWith('$link/'),
    );
  }

  void attach(String owner, WidgetData data) => prepare(owner, data)().ignore();

  /// A launcher refresh may be cancelled or rejected by the host. Build the
  /// links now and replace the previous grants only after the write succeeds.
  Future<bool> Function() prepare(String owner, WidgetData data) {
    final old = _prefs.getStringList(_key) ?? const <String>[];
    final next = <String>{};
    for (final kind in [HomeKind.watch, HomeKind.read]) {
      final card = data[kind.name] as WidgetData?;
      if (card == null) continue;
      // The host may still display the previous complete card during a
      // refresh. Retain only links from that exact widget and privacy scope.
      final fallback = card['fallbackKey'] as String?;
      if (fallback != null && fallback.isNotEmpty) {
        next.addAll(old.where((entry) => entry.endsWith('/$fallback')));
      }
      final cacheKey = card['cacheKey'] as String?;
      for (final item in card['items'] as List<WidgetData>) {
        final link = item['link'] as String;
        final slot = _slot(owner, Uri.parse(link).pathSegments.last);
        final previous = old
            .where((entry) => entry.startsWith('$slot/'))
            .firstOrNull;
        final token =
            previous?.split('/')[1] ?? const Uuid().v4().replaceAll('-', '');
        next.add(cacheKey == null ? '$slot/$token' : '$slot/$token/$cacheKey');
        item['link'] = '$link/$token';
      }
    }
    if (old.length != next.length || !next.every(old.contains)) {
      return () => _prefs.setStringList(_key, next.toList());
    }
    return () async => true;
  }

  void clear() {
    if (_prefs.containsKey(_key)) _prefs.remove(_key).ignore();
  }
}

final widgetAccessProvider = FutureProvider(
  (ref) async => WidgetResumeAccess(await SharedPreferences.getInstance()),
);

Future<bool> authorizeWidgetResume(
  WidgetRef ref,
  String mediaId,
  String token,
) async {
  if (!supportsHomeWidgets) return false;
  await ref.read(settingsProvider.notifier).ready;
  if (!ref.context.mounted) return false;
  final access = await ref.read(widgetAccessProvider.future);
  if (!ref.context.mounted) return false;
  final options = await ref.read(widgetPrefsProvider.future);
  final kind = MediaItem.isReadingId(mediaId) ? HomeKind.read : HomeKind.watch;
  if (!ref.context.mounted || options[kind]?.private == true) return false;
  return access.allows(ref.read(readerOwnerProvider), mediaId, token);
}
