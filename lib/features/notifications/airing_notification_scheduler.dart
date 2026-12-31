import 'dart:io' show Directory, File, FileSystemException, Platform;
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../app/app_routes.dart';
import '../../app/localization/app_localizations.dart';
import '../../core/cache/artwork_thumbnail.dart';
import '../../core/utils/serial_async_executor.dart';
import '../../shared/models/anilist_models.dart';
import 'airing_notification_scope.dart';

enum NotificationAccess { undecided, allowed, denied }

/// Only navigate to destinations emitted by our schedulers, including old
/// unescaped episode links that may still be in the notification center.
String? notificationRoute(String? payload) {
  if (payload == AppRoutes.notifications) return payload;
  if (payload == null) return null;
  final match = RegExp(
    r'^/media/anilist(?::|%3[Aa])(?:anime(?::|%3[Aa]))?([1-9][0-9]*)$',
  ).firstMatch(payload);
  if (match == null) return null;
  final id = int.tryParse(match[1]!);
  return id == null ? null : AppRoutes.mediaDetailsPath('anilist:$id');
}

typedef _Reminder = ({
  DateTime at,
  String title,
  String body,
  String route,
  String poster,
});

// A fresh instance also invalidates in-flight downloads from an earlier
// session, even if a different account follows the very same episode.
class _PendingReminder {
  _PendingReminder(this.content);

  final _Reminder content;
  File? androidPoster;
}

class AiringNotificationScheduler {
  AiringNotificationScheduler._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static var _updates = SerialAsyncExecutor();
  static final _scheduled = <int, _PendingReminder>{};
  static var _loadPoster = artworkThumbnail;
  static var _cacheRoot = getTemporaryDirectory;

  static bool _initialized = false;
  static bool _channelsCreated = false;
  static bool? _permissionGranted;
  static bool _timeZonesInitialized = false;
  static bool _initializationFailureLogged = false;
  // Each widget test has a separate fake clock and platform channel handler.
  @visibleForTesting
  static void resetForTesting({
    Future<Uint8List?> Function(String)? loadPoster,
    Future<Directory> Function()? cacheRoot,
  }) {
    _loadPoster = loadPoster ?? artworkThumbnail;
    _cacheRoot = cacheRoot ?? getTemporaryDirectory;
    _updates = SerialAsyncExecutor();
    _scheduled.clear();
    _initialized = false;
    _permissionGranted = null;
    _channelsCreated = false;
    onTap = null;
  }

  static ValueChanged<String>? onTap;
  static const iosNotifications = MethodChannel('mirushin/notifications');
  static bool get isIOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static Future<NotificationAccess> iosAccess() async {
    final value = await iosNotifications.invokeMethod<String>('access');
    return NotificationAccess.values.byName(value!);
  }

  static Future<bool> openIOSSettings() async =>
      await iosNotifications.invokeMethod<bool>('openSettings') == true;

  static Future<bool> enableInbox() async =>
      isSupported &&
      await _ensureInitialized() &&
      await _ensurePermissions(explicit: true);

  static Future<bool> showInbox(String body, {bool test = false}) async {
    if (!isSupported || !await _ensureInitialized()) return false;
    if (isIOS && !await _ensurePermissions()) return false;
    await _plugin.show(
      id: test ? 2147483646 : 2147483647,
      title: 'MiruShin · AniList',
      body: body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails('anilist_inbox', 'AniList'),
        iOS: DarwinNotificationDetails(),
        macOS: DarwinNotificationDetails(),
      ),
      payload: AppRoutes.notifications,
    );
    return true;
  }

  static Future<String?> launchRoute() async {
    if (!isSupported || !await _ensureInitialized()) return null;
    final launch = await _plugin.getNotificationAppLaunchDetails();
    return launch?.didNotificationLaunchApp == true
        ? notificationRoute(launch?.notificationResponse?.payload)
        : null;
  }

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get isSupported {
    if (kIsWeb) return false;
    return Platform.isAndroid || isIOS || Platform.isMacOS;
  }

  static Future<void> syncAnimeList(
    List<AniListAnimeListFolder> folders, {
    required bool enabled,
    AiringNotificationScope scope = AiringNotificationScope.all,
    Locale? locale,
  }) async {
    final artwork = <Future<void> Function()>[];
    await _updates
        .run(() async {
          if (!isSupported) return;
          if (!enabled) {
            await _cancelAll();
            return;
          }
          final l10n = await AppLocalizations.load(
            locale ?? PlatformDispatcher.instance.locale,
          );
          if (!await _ensureReady(l10n)) return;

          final now = DateTime.now();
          final pending = {
            for (final request in await _plugin.pendingNotificationRequests())
              request.id: request,
          };
          final desired = <int>{};
          var failed = false;
          final entries = upcomingAirings(folders, now, scope);
          // iOS retains a limited number of pending requests. Keep the soonest ones.
          final upcoming = isIOS ? entries.take(60) : entries;
          for (final entry in upcoming) {
            final media = MediaItemSnapshot.fromEntry(entry);
            final id = _notificationId(media.anilistId, entry.nextEpisode!);
            if (!desired.add(id)) continue;
            // Too late to schedule safely, but keep a reminder already pending.
            if (!entry.airingAt!.isAfter(now.add(const Duration(minutes: 1)))) {
              continue;
            }
            final reminder = (
              at: entry.airingAt!,
              title: media.title,
              body: l10n.tf('Episode {number} is now available', {
                'number': entry.nextEpisode!,
              }),
              route: AppRoutes.mediaDetailsPath(media.routeId),
              poster: media.posterUrl,
            );
            final previous = _scheduled[id];
            if (previous != null &&
                previous.content == reminder &&
                pending.containsKey(id)) {
              // Android reads the image at delivery. Restore an evicted file
              // without discarding the alarm or duplicating an active fetch.
              final file = previous.androidPoster;
              if (file == null || await file.exists()) continue;
              previous.androidPoster = null;
              artwork.add(() => _attachPoster(id, previous, l10n));
              continue;
            }
            _scheduled.remove(id);
            try {
              // Register every reminder before doing any network work. Replacing
              // the same pending ID later keeps a single alert even offline.
              await _scheduleEntry(id, reminder, l10n);
              final request = _scheduled[id] = _PendingReminder(reminder);
              if (reminder.poster.isNotEmpty) {
                artwork.add(() => _attachPoster(id, request, l10n));
              }
            } on Object catch (error) {
              failed = true;
              debugPrint('Unable to schedule airing notification: $error');
            }
          }
          _scheduled.removeWhere((id, _) => !desired.contains(id));
          if (failed) return;
          for (final request in pending.values) {
            if (desired.contains(request.id) ||
                request.payload?.startsWith('/media/') != true) {
              continue;
            }
            await _plugin.cancel(id: request.id);
            _scheduled.remove(request.id);
          }
          await _prunePosters(desired);
        })
        .catchError((Object error) {
          debugPrint('Could not reconcile airing notifications: $error');
        });

    // Download outside the serial queue so sign-out and changes to the
    // library take effect even while the image server is slow.
    for (var i = 0; i < artwork.length; i += 3) {
      await Future.wait(artwork.skip(i).take(3).map((load) => load()));
    }
  }

  static Future<void> _attachPoster(
    int id,
    _PendingReminder request,
    AppLocalizations l10n,
  ) async {
    final reminder = request.content;
    bool current() =>
        _scheduled[id] == request &&
        reminder.at.isAfter(DateTime.now().add(const Duration(minutes: 1)));
    if (!current()) return;
    try {
      final bytes = await _loadPoster(reminder.poster);
      if (!current()) return;
      if (bytes == null || bytes.isEmpty) {
        // Leave the text request in place and retry on the next sync.
        _scheduled.remove(id);
        return;
      }
      await _updates.run(() async {
        if (!current()) return;
        request.androidPoster = await _scheduleEntry(
          id,
          reminder,
          l10n,
          poster: bytes,
        );
      });
    } on Object {
      // A rejected attachment cannot cancel the text request.
      if (current()) _scheduled.remove(id);
    }
  }

  static Future<void> cancelAll({bool includeDelivered = false}) =>
      _updates.run(() => _cancelAll(includeDelivered: includeDelivered));

  static Future<void> _cancelAll({bool includeDelivered = false}) async {
    // Even if cancellation fails, a late download must never re-arm an alert.
    _scheduled.clear();
    if (!isSupported || !await _ensureInitialized()) return;
    try {
      // Turning off airing reminders must not dismiss delivered inbox alerts.
      if (includeDelivered) {
        await _plugin.cancelAll();
      } else {
        await _plugin.cancelAllPendingNotifications();
      }
    } on Object catch (error) {
      debugPrint('Unable to clear airing notifications: $error');
    } finally {
      await _prunePosters(const {}, clear: true);
    }
  }

  static Future<Directory> _posterDirectory() async {
    final root = await _cacheRoot();
    return Directory(p.join(root.path, 'mirushin-airing'));
  }

  static Future<void> _prunePosters(
    Set<int> pending, {
    bool clear = false,
  }) async {
    // iOS waits for the system to import each file before returning, so
    // _scheduleEntry already cleaned it up. Avoid disk I/O on a text sync.
    if (isIOS) return;
    try {
      final directory = await _posterDirectory();
      if (!await directory.exists()) return;
      final cutoff = DateTime.now().subtract(const Duration(hours: 1));
      await for (final file in directory.list(followLinks: false)) {
        if (file is! File) continue;
        if (!clear) {
          if (_isAndroid) {
            final id = int.tryParse(p.basenameWithoutExtension(file.path));
            if (pending.contains(id) &&
                _scheduled[id]?.content.poster.isEmpty != true) {
              continue;
            }
          } else if ((await file.lastModified()).isAfter(cutoff)) {
            // macOS can still be importing an attachment after add() returns.
            continue;
          }
        }
        await file.delete();
      }
    } on Object {
      // Attachment storage is disposable. Never block reminders on cleanup.
    }
  }

  static Future<File?> _scheduleEntry(
    int id,
    _Reminder reminder,
    AppLocalizations l10n, {
    Uint8List? poster,
  }) async {
    File? image;
    var accepted = false;
    try {
      if (poster != null) {
        final directory = await _posterDirectory();
        await directory.create(recursive: true);
        // Apple moves each attachment into its own store. Android reads
        // the file when the alarm fires, so keep one private copy per ID.
        final name = _isAndroid
            ? '$id.png'
            : '$id-${DateTime.now().microsecondsSinceEpoch}.png';
        image = File(p.join(directory.path, name));
        await image.writeAsBytes(poster, flush: true);
      }
      final apple = DarwinNotificationDetails(
        attachments: image == null || _isAndroid
            ? null
            : [DarwinNotificationAttachment(image.path, hideThumbnail: false)],
      );
      final picture = _isAndroid && image != null
          ? FilePathAndroidBitmap(image.path)
          : null;
      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          'airing_episode_channel',
          l10n.t('Episode releases'),
          channelDescription: l10n.t(
            'Notifications when new anime episodes air',
          ),
          importance: Importance.high,
          priority: Priority.high,
          largeIcon: picture,
          styleInformation: picture == null
              ? null
              : BigPictureStyleInformation(
                  picture,
                  hideExpandedLargeIcon: true,
                  contentTitle: reminder.title,
                  summaryText: reminder.body,
                ),
        ),
        iOS: apple,
        macOS: apple,
      );
      Future<void> schedule(AndroidScheduleMode mode) => _plugin.zonedSchedule(
        id: id,
        title: reminder.title,
        body: reminder.body,
        scheduledDate: tz.TZDateTime.from(reminder.at, tz.local),
        notificationDetails: details,
        payload: reminder.route,
        androidScheduleMode: mode,
      );
      try {
        await schedule(AndroidScheduleMode.exactAllowWhileIdle);
      } catch (_) {
        if (!_isAndroid) rethrow;
        await schedule(AndroidScheduleMode.inexactAllowWhileIdle);
      }
      accepted = true;
      return _isAndroid ? image : null;
    } finally {
      if (image != null && (isIOS || !accepted)) {
        try {
          await image.delete();
        } on FileSystemException {
          // The OS can already have removed the temporary attachment.
        }
      }
    }
  }

  static Future<bool> _ensureReady(AppLocalizations l10n) async {
    if (!await _ensureInitialized()) return false;
    _ensureTimeZones();
    if (!await _ensurePermissions()) return false;
    await _ensureAndroidChannel(l10n);
    return true;
  }

  static Future<bool> _ensureInitialized() async {
    if (_initialized) return true;
    const DarwinInitializationSettings darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    try {
      await _plugin.initialize(
        onDidReceiveNotificationResponse: (event) {
          final route = notificationRoute(event.payload);
          if (route != null) onTap?.call(route);
        },
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: darwin,
          macOS: darwin,
        ),
      );
      _initialized = true;
      _initializationFailureLogged = false;
      return true;
    } catch (error) {
      if (kDebugMode && !_initializationFailureLogged) {
        _initializationFailureLogged = true;
        debugPrint('Airing notifications are unavailable: $error');
      }
      return false;
    }
  }

  static void _ensureTimeZones() {
    if (_timeZonesInitialized) return;
    tz_data.initializeTimeZones();
    _timeZonesInitialized = true;
  }

  static Future<bool> _ensurePermissions({bool explicit = false}) async {
    if (isIOS) {
      // Re-read iOS settings after a refusal or a change in Settings. Never
      // prompt just because the library refreshed.
      if (!explicit) return await iosAccess() == NotificationAccess.allowed;
      final IOSFlutterLocalNotificationsPlugin? ios = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      return await ios?.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ==
          true;
    }
    if (_permissionGranted != null && !explicit) return _permissionGranted!;
    bool? allowed;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      final MacOSFlutterLocalNotificationsPlugin? mac = _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >();
      allowed = await mac?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
    } else if (_isAndroid) {
      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      allowed = await android?.requestNotificationsPermission();
    }
    return _permissionGranted = allowed == true;
  }

  static Future<void> _ensureAndroidChannel(AppLocalizations l10n) async {
    if (_channelsCreated || !_isAndroid) return;
    final AndroidFlutterLocalNotificationsPlugin? android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await android?.createNotificationChannel(
      AndroidNotificationChannel(
        'airing_episode_channel',
        l10n.t('Episode releases'),
        description: l10n.t('Notifications when new anime episodes air'),
        importance: Importance.high,
      ),
    );
    _channelsCreated = true;
  }

  static int _notificationId(int mediaId, int episode) {
    return (((mediaId & 0x1fffff) * 1000) + (episode % 1000)) & 0x7fffffff;
  }
}

class MediaItemSnapshot {
  const MediaItemSnapshot({
    required this.anilistId,
    required this.routeId,
    required this.title,
    required this.posterUrl,
  });

  final int anilistId;
  final String routeId;
  final String title;
  final String posterUrl;

  factory MediaItemSnapshot.fromEntry(AniListAnimeListEntry entry) {
    final String? externalId = entry.mediaItem.externalIds['anilist'];
    final int anilistId =
        int.tryParse(externalId ?? '') ??
        int.tryParse(entry.mediaItem.id.split(':').last) ??
        entry.id;
    final String routeId = entry.mediaItem.id.startsWith('anilist')
        ? entry.mediaItem.id
        : 'anilist:$anilistId';
    return MediaItemSnapshot(
      anilistId: anilistId,
      routeId: routeId,
      title: entry.mediaItem.title,
      posterUrl: airingPosterUrl(entry.mediaItem) ?? '',
    );
  }
}
