import 'dart:io' show Directory, File, Platform;
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../app/app_routes.dart';
import '../../app/localization/app_localizations.dart';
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

class AiringNotificationScheduler {
  AiringNotificationScheduler._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static var _updates = SerialAsyncExecutor();
  static final _scheduled = <int, (DateTime, String, String)>{};

  static bool _initialized = false;
  static bool _channelsCreated = false;
  static bool? _permissionGranted;
  static bool _timeZonesInitialized = false;
  static bool _initializationFailureLogged = false;
  // Each widget test has a separate fake clock and platform channel handler.
  @visibleForTesting
  static void resetForTesting() {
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

  static bool get isSupported {
    if (kIsWeb) return false;
    return Platform.isAndroid || isIOS || Platform.isMacOS;
  }

  static Future<void> syncAnimeList(
    List<AniListAnimeListFolder> folders, {
    required bool enabled,
    AiringNotificationScope scope = AiringNotificationScope.all,
    Locale? locale,
  }) => _updates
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
          final signature = (
            entry.airingAt!,
            media.title,
            l10n.locale.languageCode,
          );
          if (_scheduled[id] == signature && pending.containsKey(id)) continue;
          try {
            await _scheduleEntry(entry, l10n);
            _scheduled[id] = signature;
          } on Object catch (error) {
            failed = true;
            debugPrint('Unable to schedule airing notification: $error');
          }
        }
        if (failed) return;
        for (final request in pending.values) {
          if (desired.contains(request.id) ||
              request.payload?.startsWith('/media/') != true) {
            continue;
          }
          await _plugin.cancel(id: request.id);
          _scheduled.remove(request.id);
        }
      })
      .catchError((Object error) {
        debugPrint('Could not reconcile airing notifications: $error');
      });

  static Future<void> cancelAll({bool includeDelivered = false}) =>
      _updates.run(() => _cancelAll(includeDelivered: includeDelivered));

  static Future<void> _cancelAll({bool includeDelivered = false}) async {
    if (!isSupported || !await _ensureInitialized()) return;
    try {
      // Turning off airing reminders must not dismiss delivered inbox alerts.
      if (includeDelivered) {
        await _plugin.cancelAll();
      } else {
        await _plugin.cancelAllPendingNotifications();
      }
      _scheduled.clear();
    } on Object catch (error) {
      debugPrint('Unable to clear airing notifications: $error');
    }
  }

  static Future<void> _scheduleEntry(
    AniListAnimeListEntry entry,
    AppLocalizations l10n,
  ) async {
    final DateTime airingAt = entry.airingAt!;
    final int episode = entry.nextEpisode!;
    final MediaItemSnapshot media = MediaItemSnapshot.fromEntry(entry);
    // Schedule on iOS without a network dependency or a temporary attachment.
    final String? imagePath = isIOS
        ? null
        : await _downloadPoster(
            media,
          ).timeout(const Duration(milliseconds: 500), onTimeout: () => null);
    final tz.TZDateTime scheduledDate = tz.TZDateTime.from(airingAt, tz.local);
    final String body = l10n.tf('Episode {number} is now available', {
      'number': episode,
    });

    final NotificationDetails details = NotificationDetails(
      android: AndroidNotificationDetails(
        'airing_episode_channel',
        l10n.t('Episode releases'),
        channelDescription: l10n.t('Notifications when new anime episodes air'),
        importance: Importance.high,
        priority: Priority.high,
        styleInformation: imagePath == null
            ? null
            : BigPictureStyleInformation(
                FilePathAndroidBitmap(imagePath),
                largeIcon: FilePathAndroidBitmap(imagePath),
                contentTitle: media.title,
                summaryText: body,
              ),
      ),
      iOS: const DarwinNotificationDetails(),
      macOS: DarwinNotificationDetails(
        attachments: imagePath == null
            ? null
            : <DarwinNotificationAttachment>[
                DarwinNotificationAttachment(imagePath),
              ],
      ),
    );

    final int id = _notificationId(media.anilistId, episode);
    try {
      await _plugin.zonedSchedule(
        id: id,
        title: media.title,
        body: body,
        scheduledDate: scheduledDate,
        notificationDetails: details,
        payload: AppRoutes.mediaDetailsPath(media.routeId),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );
    } catch (_) {
      if (!Platform.isAndroid) rethrow;
      await _plugin.zonedSchedule(
        id: id,
        title: media.title,
        body: body,
        scheduledDate: scheduledDate,
        notificationDetails: details,
        payload: AppRoutes.mediaDetailsPath(media.routeId),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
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
    if (Platform.isMacOS) {
      final MacOSFlutterLocalNotificationsPlugin? mac = _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >();
      allowed = await mac?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
    } else if (Platform.isAndroid) {
      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      allowed = await android?.requestNotificationsPermission();
    }
    return _permissionGranted = allowed == true;
  }

  static Future<void> _ensureAndroidChannel(AppLocalizations l10n) async {
    if (_channelsCreated || !Platform.isAndroid) return;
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

  static Future<String?> _downloadPoster(MediaItemSnapshot media) async {
    final Uri? uri = Uri.tryParse(media.posterUrl);
    if (uri == null || !uri.hasScheme) return null;
    try {
      final Directory directory = await getTemporaryDirectory();
      final String fileName = _safeFileName(media.title, media.anilistId);
      final String filePath = p.join(directory.path, fileName);
      final File file = File(filePath);
      if (await file.exists()) return filePath;
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 2),
          receiveTimeout: const Duration(seconds: 2),
        ),
      );
      try {
        await dio.downloadUri(uri, filePath);
      } finally {
        dio.close();
      }
      return filePath;
    } catch (_) {
      return null;
    }
  }

  static String _safeFileName(String title, int mediaId) {
    final String cleaned = title
        .replaceAll(RegExp(r'[^\w\d]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .toLowerCase();
    return 'airing_${mediaId}_$cleaned.jpg';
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
